"use strict";

const {FieldValue} = require("firebase-admin/firestore");
const {getStorage} = require("firebase-admin/storage");
const {RegistrationError, verifiedPhoneAuth} = require("./register_resident");
const {normalizeCommunityId} = require("./tenant_management");
const {commercialPaymentState} = require("./subscription_commercial_record");
const {requireAdminScope, notifyAdmin} = require("./subscription_commercial_submission");

const fail = (code, message) => { throw new RegistrationError(code, message); };
const money = value => "INR " + (value / 100).toFixed(2);
const pdfEscape = value => String(value ?? "").replace(/\\/g, "\\\\").replace(/\(/g, "\\(").replace(/\)/g, "\\)").replace(/[^\x20-\x7E]/g, "?");
function receiptPdf(receipt) {
  const nl = String.fromCharCode(10);
  const rows = [
    "HOMINODE - SUBSCRIPTION PAYMENT RECEIPT",
    "Receipt number: " + receipt.receiptNumber,
    "Community: " + (receipt.communityName || receipt.communityId),
    "Community ID: " + receipt.communityId,
    "Plan: " + receipt.planId,
    "Contract: " + new Date(receipt.contractStartsAtMs).toISOString().slice(0, 10) + " to " + new Date(receipt.contractEndsAtMs).toISOString().slice(0, 10),
    "Payment date: " + new Date(receipt.paidAtMs).toISOString().slice(0, 10),
    "Receipt generated: " + new Date(receipt.generatedAtMs).toISOString(),
    "Amount received: " + money(receipt.amountMinor),
    "Method: " + receipt.method,
    "Transaction reference: " + (receipt.reference || "Not provided"),
    "Installment: " + receipt.installment,
    "Contract amount: " + money(receipt.totalAmountMinor),
    "Paid to date: " + money(receipt.totalPaidMinor),
    "Remaining balance: " + money(receipt.remainingMinor),
    "Verification status: APPROVED",
    "Verified by Super Admin: " + receipt.verifiedBy
  ];
  const stream = "BT /F1 10 Tf 50 790 Td 14 TL " +
    rows.map((line, i) => (i ? "T* " : "") + "(" + pdfEscape(line) + ") Tj").join(" ") + " ET";
  const objects = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    "<< /Length " + Buffer.byteLength(stream, "ascii") + " >>" + nl + "stream" + nl + stream + nl + "endstream"
  ];
  let pdf = "%PDF-1.4" + nl;
  const offsets = [0];
  objects.forEach((obj, i) => {
    offsets.push(Buffer.byteLength(pdf, "ascii"));
    pdf += (i + 1) + " 0 obj" + nl + obj + nl + "endobj" + nl;
  });
  const xref = Buffer.byteLength(pdf, "ascii");
  pdf += "xref" + nl + "0 " + (objects.length + 1) + nl + "0000000000 65535 f " + nl;
  offsets.slice(1).forEach(offset => { pdf += String(offset).padStart(10, "0") + " 00000 n " + nl; });
  pdf += "trailer" + nl + "<< /Size " + (objects.length + 1) + " /Root 1 0 R >>" + nl +
    "startxref" + nl + xref + nl + "%%EOF";
  return Buffer.from(pdf, "ascii");
}

async function reviewCommercialSubscriptionPaymentCore({db, auth, data, messaging, now = Date.now}) {
  const {uid, phoneNumber} = verifiedPhoneAuth(auth);
  if (!data || typeof data !== "object" || !["approve", "reject"].includes(data.decision) ||
      typeof data.submissionId !== "string" || !data.submissionId ||
      Object.keys(data).some(key => !["submissionId", "decision", "reason"].includes(key))) {
    fail("invalid-argument", "Invalid payment review request.");
  }
  const profile = await requireAdminScope(db, uid, phoneNumber, "GLOBAL");
  if (profile.role !== "superAdmin") fail("permission-denied", "An active Super Admin is required.");
  const reason = typeof data.reason === "string" ? data.reason.trim() : "";
  if (data.decision === "reject" && (!reason || reason.length > 500)) {
    fail("invalid-argument", "A rejection reason of 1–500 characters is required.");
  }
  const submissionRef = db.collection("subscriptionPaymentSubmissions").doc(data.submissionId);
  const eventRef = db.collection("subscriptionEvents").doc();
  const nowMs = now();
  const result = await db.runTransaction(async tx => {
    const submissionSnap = await tx.get(submissionRef);
    if (!submissionSnap.exists) fail("not-found", "Payment submission was not found.");
    const submission = submissionSnap.data();
    const subscriptionRef = db.collection("subscriptions").doc(submission.communityId);
    const subscriptionSnap = await tx.get(subscriptionRef);
    const communitySnap = await tx.get(db.collection("communities").doc(submission.communityId));
    if (!subscriptionSnap.exists) fail("failed-precondition", "Subscription contract was not found.");
    const record = subscriptionSnap.data();
    if (submission.status !== "pending") {
      if ((data.decision === "approve" && submission.status === "approved") ||
          (data.decision === "reject" && submission.status === "rejected")) {
        return {duplicate: true, status: submission.status, receipt: submission.receipt || null, communityId: submission.communityId, submittedBy: submission.submittedBy};
      }
      fail("failed-precondition", "This payment submission has already been reviewed.");
    }
    if (data.decision === "reject") {
      tx.update(submissionRef, {status: "rejected", reviewReason: reason,
        reviewedBy: uid, reviewedAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp()});
      tx.create(eventRef, {communityId: submission.communityId, subscriptionId: submission.communityId,
        type: "commercial_payment_rejected", schemaVersion: 2, actorUid: uid, actorRole: "superAdmin",
        submissionId: data.submissionId, reason, createdAt: FieldValue.serverTimestamp()});
      return {duplicate: false, status: "rejected", receipt: null, communityId: submission.communityId, submittedBy: submission.submittedBy};
    }
    if (record.schemaVersion !== 2 || record.planId === "promotional" ||
        record.startsAtMs !== submission.contractStartsAtMs || !Array.isArray(record.obligations)) {
      fail("failed-precondition", "The submitted payment does not match the current paid contract.");
    }
    const matches = record.obligations.filter(item => item.installment === submission.installment);
    if (matches.length !== 1) fail("failed-precondition", "Installment not found.");
    const obligation = matches[0];
    const outstanding = obligation.amountMinor - (obligation.verifiedPaidMinor ?? 0);
    if (submission.amountMinor > outstanding) fail("failed-precondition", "The approved amount exceeds the remaining installment balance.");
    const verifiedPaidMinor = (obligation.verifiedPaidMinor ?? 0) + submission.amountMinor;
    const obligations = record.obligations.map(item => item.installment === submission.installment ? {...item, verifiedPaidMinor} : item);
    const state = commercialPaymentState({...record, obligations}, nowMs);
    const paymentState = state.obligations.find(item => item.installment === submission.installment);
    const totalPaidMinor = obligations.reduce((sum, item) => sum + (item.verifiedPaidMinor ?? 0), 0);
    const totalAmountMinor = obligations.reduce((sum, item) => sum + item.amountMinor, 0);
    const receiptCounterRef = db.collection("subscriptionReceiptCounters").doc("global");
    const counterSnap = await tx.get(receiptCounterRef);
    const nextNumber = (counterSnap.exists ? counterSnap.data().value : 0) + 1;
    const receiptNumber = "HOM-" + String(nextNumber).padStart(8, "0");
    const receipt = {
      receiptNumber, communityId: submission.communityId,
      communityName: communitySnap.data()?.name || communitySnap.data()?.communityName || submission.communityId,
      planId: record.planId,
      contractStartsAtMs: record.startsAtMs, contractEndsAtMs: record.endsAtMs,
      paidAtMs: submission.paidAtMs, generatedAtMs: nowMs, amountMinor: submission.amountMinor,
      method: submission.method, reference: submission.reference || null, installment: submission.installment,
      totalAmountMinor, totalPaidMinor, remainingMinor: totalAmountMinor - totalPaidMinor,
      verifiedBy: uid, status: "approved", currency: "INR",
      storagePath: "private_subscription_receipts/" + submission.communityId + "/" + receiptNumber + ".pdf"
    };
    tx.set(receiptCounterRef, {value: nextNumber, updatedAt: FieldValue.serverTimestamp()});
    tx.update(subscriptionRef, {obligations, updatedBy: uid, updatedAt: FieldValue.serverTimestamp()});
    tx.update(submissionRef, {status: "approved", reviewedBy: uid, reviewedAt: FieldValue.serverTimestamp(),
      receipt, updatedAt: FieldValue.serverTimestamp()});
    tx.create(eventRef, {communityId: submission.communityId, subscriptionId: submission.communityId,
      type: "commercial_payment_verified", schemaVersion: 2, actorUid: uid, actorRole: "superAdmin",
      submissionId: data.submissionId, receiptNumber, installment: submission.installment,
      amountMinor: submission.amountMinor, current: {verifiedPaidMinor, outstandingMinor: paymentState.outstandingMinor},
      createdAt: FieldValue.serverTimestamp()});
    return {duplicate: false, status: "approved", receipt, communityId: submission.communityId, submittedBy: submission.submittedBy};
  });
  if (result.status === "approved" && result.receipt) {
    const bucket = getStorage().bucket();
    const file = bucket.file(result.receipt.storagePath);
    const [exists] = await file.exists();
    if (!exists) {
      await file.save(receiptPdf(result.receipt), {resumable: false, contentType: "application/pdf",
        metadata: {metadata: {receiptNumber: result.receipt.receiptNumber, communityId: result.receipt.communityId}}});
    }
  }
  if (!result.duplicate && messaging) {
    await notifyAdmin({db, messaging, recipientUid: result.submittedBy, communityId: result.communityId,
      eventId: data.submissionId,
      title: result.status === "approved" ? "Subscription payment approved" : "Subscription payment rejected",
      message: result.status === "approved" ? "Your subscription payment was approved. Your receipt is ready." :
        "Your subscription payment was rejected. Please review the payment details and contact Hominode support if needed.",
      eventType: result.status === "approved" ? "subscription_payment_approved" : "subscription_payment_rejected"});
  }
  return result;
}

async function getCommercialSubscriptionReceiptCore({db, auth, data, now = Date.now}) {
  const {uid, phoneNumber} = verifiedPhoneAuth(auth);
  if (typeof data?.submissionId !== "string" || Object.keys(data).some(key => key !== "submissionId")) {
    fail("invalid-argument", "A valid submission ID is required.");
  }
  const ref = db.collection("subscriptionPaymentSubmissions").doc(data.submissionId);
  const snapshot = await ref.get();
  if (!snapshot.exists || snapshot.data().status !== "approved" || !snapshot.data().receipt) {
    fail("not-found", "Approved receipt was not found.");
  }
  const submission = snapshot.data();
  await requireAdminScope(db, uid, phoneNumber, submission.communityId);
  const [bytes] = await getStorage().bucket().file(submission.receipt.storagePath).download();
  return {receiptNumber: submission.receipt.receiptNumber, contentBase64: bytes.toString("base64")};
}

module.exports = {reviewCommercialSubscriptionPaymentCore, getCommercialSubscriptionReceiptCore, receiptPdf};

"use strict";

const {FieldValue} = require("firebase-admin/firestore");
const {getStorage} = require("firebase-admin/storage");
const {RegistrationError, verifiedPhoneAuth} = require("./register_resident");
const {normalizeCommunityId} = require("./tenant_management");
const {commercialPaymentState, assignedPaymentSchedule} = require("./subscription_commercial_record");
const {requireAdminScope, notifyAdmin} = require("./subscription_commercial_submission");

const fail = (code, message) => { throw new RegistrationError(code, message); };
const path = require("node:path");
const sharp = require("sharp");
const money = value => "INR " + new Intl.NumberFormat("en-IN", {minimumFractionDigits: 2, maximumFractionDigits: 2}).format(value / 100);
const date = ms => new Intl.DateTimeFormat("en-GB", {timeZone: "Asia/Kolkata", day: "2-digit", month: "short", year: "numeric"}).format(ms);
const dateTime = ms => date(ms) + " " + new Intl.DateTimeFormat("en-GB", {timeZone: "Asia/Kolkata", hour: "2-digit", minute: "2-digit", hourCycle: "h23"}).format(ms) + " IST";
const pdfEscape = value => String(value ?? "").replace(/\\/g, "\\\\").replace(/\(/g, "\\(").replace(/\)/g, "\\)").replace(/[^\x20-\x7E]/g, "?");

async function receiptPdf(receipt) {
  const logo = await sharp(path.join(__dirname, "../assets/hominode-report-logo.png"))
    .flatten({background: "#ffffff"}).trim({threshold: 12})
    .resize(420, 240, {fit: "inside", withoutEnlargement: true})
    .jpeg({quality: 90}).toBuffer({resolveWithObject: true});
  const navy = "0.09 0.17 0.27", teal = "0.04 0.36 0.38", muted = "0.29 0.35 0.42";
  const pale = "0.94 0.97 0.97", line = "0.83 0.87 0.89", white = "1 1 1";
  const ops = [];
  const rect = (x,y,w,h,color) => ops.push(color + " rg " + [x,y,w,h].join(" ") + " re f");
  const rule = (x,y,w) => ops.push(line + " RG 0.7 w " + x + " " + y + " m " + (x+w) + " " + y + " l S");
  const text = (value,x,y,size=11,bold=false,color=navy) => ops.push("BT /" + (bold ? "F2" : "F1") + " " + size + " Tf " + color + " rg 1 0 0 1 " + x + " " + y + " Tm (" + pdfEscape(value) + ") Tj ET");
  // Conservative text widths for the built-in Helvetica fonts, including long references.
  const width = (value,size) => [...String(value)].reduce((sum,c)=>sum+(c===" "||/[ilI1.,:;!]/.test(c)?0.34:/[MW@%]/.test(c)?0.95:0.66)*size,0);
  const fitted = (value,x,y,max,size,bold=false,color=navy) => {
    const v=String(value ?? "");
    const actual=Math.min(size, max/Math.max(width(v,1),1));
    text(v,x,y,Math.max(1,Math.floor(actual*10)/10),bold,color);
  };
  const label = (value,x,y) => text(value,x,y,9,true,muted);
  const field = (name,value,x,y,max=235) => {label(name,x,y);fitted(value,x,y-17,max,12,true);};
  const section = (name,y) => {text(name,42,y,11,true,teal);rule(42,y-9,511);};
  rect(0,830,595,12,teal);
  const scale=Math.min(135/logo.info.width,58/logo.info.height);
  const lw=logo.info.width*scale, lh=logo.info.height*scale;
  ops.push("q "+lw+" 0 0 "+lh+" 42 "+(780-lh/2)+" cm /Logo Do Q");
  text("HOMINODE",200,791,20,true);
  text("SUBSCRIPTION PAYMENT RECEIPT",200,772,11,true,teal);
  fitted(receipt.communityName || receipt.communityId,42,713,511,27,true);
  text("Community ID: "+receipt.communityId,42,693,10,false,muted);
  rule(42,678,511);
  field("RECEIPT NUMBER",receipt.receiptNumber,42,655);
  field("ISSUED ON",dateTime(receipt.generatedAtMs),310,655);
  rect(42,542,511,70,pale);
  label("AMOUNT RECEIVED",56,588);
  fitted(money(receipt.amountMinor),56,558,300,25,true,teal);
  rect(421,564,116,26,teal);
  text("APPROVED",443,573,11,true,white);
  section("SUBSCRIPTION DETAILS",516);
  const plan = {premium:"Hominode Premium",essential:"Hominode Essential",promotional:"Hominode Promotional"}[receipt.planId] || receipt.planId;
  field("PLAN",plan,42,484);
  field("SCHEDULED PAYMENT",receipt.paymentSchedule === "yearly" ? "Annual payment" : receipt.paymentSchedule === "half-yearly" ? (receipt.installment === 1 ? "First half-yearly payment" : "Second half-yearly payment") : "Installment " + receipt.installment,310,484);
  field("CONTRACT PERIOD",date(receipt.contractStartsAtMs)+" to "+date(receipt.contractEndsAtMs),42,441,511);
  section("PAYMENT DETAILS",395);
  field("PAYMENT DATE",date(receipt.paidAtMs),42,363);
  field("PAYMENT METHOD",({bank_transfer:"Bank transfer",upi:"UPI"})[receipt.method] || receipt.method,310,363);
  label("TRANSACTION REFERENCE",42,320);
  const reference=String(receipt.reference || "Not provided");
  // Split long references rather than truncating them.
  const refLines=[]; let part="";
  for(const c of reference){if(part && width(part+c,11)>511){refLines.push(part);part="";}part+=c;}
  if(part)refLines.push(part);
  refLines.forEach((v,i)=>text(v,42,303-i*14,11,true));
  section("CONTRACT PAYMENT SUMMARY",254);
  const summaryRow=(name,amount,y,bold=false)=>{
    text(name,55,y,11,bold);
    const value=money(amount);
    const size=bold?14:12;
    text(value,540-width(value,size),y,size,bold,bold?teal:navy);
  };
  summaryRow("Contract amount",receipt.totalAmountMinor,224);
  summaryRow("Total verified paid to date",receipt.totalPaidMinor,198);
  rect(42,150,511,34,pale);
  summaryRow("Remaining balance",receipt.remainingMinor,162,true);
  text("Verified by Hominode Super Admin",42,119,11,true);
  text("Verification status: Approved",42,102,10,false,muted);
  rule(42,82,511);
  text("System-generated receipt. No signature required.",42,61,10,false,muted);
  text("Subscription payment only - not a community maintenance bill.",42,45,9,false,muted);

  const stream=Buffer.from(ops.join("\n"),"ascii");
  const streamObject=(dict,bytes)=>Buffer.concat([Buffer.from(dict+" /Length "+bytes.length+" >>\nstream\n","ascii"),bytes,Buffer.from("\nendstream","ascii")]);
  const objects=[
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 4 0 R /F2 5 0 R >> /XObject << /Logo 7 0 R >> >> /Contents 6 0 R >>",
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold >>",
    streamObject("<<",stream),
    streamObject("<< /Type /XObject /Subtype /Image /Width "+logo.info.width+" /Height "+logo.info.height+" /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode",logo.data),
  ];
  const chunks=[Buffer.from("%PDF-1.4\n","ascii")],offsets=[0];
  let length=chunks[0].length;
  objects.forEach((obj,i)=>{
    offsets.push(length);
    const chunk=Buffer.concat([Buffer.from((i+1)+" 0 obj\n","ascii"),Buffer.isBuffer(obj)?obj:Buffer.from(obj,"ascii"),Buffer.from("\nendobj\n","ascii")]);
    chunks.push(chunk);length+=chunk.length;
  });
  const xref=length;
  chunks.push(Buffer.from("xref\n0 "+(objects.length+1)+"\n0000000000 65535 f \n"+
    offsets.slice(1).map(n=>String(n).padStart(10,"0")+" 00000 n \n").join("")+
    "trailer\n<< /Size "+(objects.length+1)+" /Root 1 0 R >>\nstartxref\n"+xref+"\n%%EOF","ascii"));
  return Buffer.concat(chunks);
}

const {paymentContract,pendingConversion,activatedConversionContract,writeConversionActivation}=require("./subscription_promotional_conversion");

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
    const root = subscriptionSnap.data();
    const record = paymentContract(root);
    const conversion = pendingConversion(root);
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
    if (record?.schemaVersion !== 2 || (conversion && submission.installment !== 1) ||
        record.startsAtMs !== submission.contractStartsAtMs || !Array.isArray(record.obligations)) {
      fail("failed-precondition", "The submitted payment does not match the current paid contract.");
    }
    try { assignedPaymentSchedule(record); }
    catch (e) { fail("failed-precondition", e.message); }
    const matches = record.obligations.filter(item => item.installment === submission.installment);
    if (matches.length !== 1) fail("failed-precondition", "Installment not found.");
    const obligation = matches[0];
    const outstanding = obligation.amountMinor - (obligation.verifiedPaidMinor ?? 0);
    if (outstanding <= 0 || submission.amountMinor !== outstanding) fail("failed-precondition", "The submitted amount must equal the full outstanding scheduled payment amount. Reject an incorrect payment report and request a corrected submission.");
    const verifiedPaidMinor = (obligation.verifiedPaidMinor ?? 0) + submission.amountMinor;
    const obligations = record.obligations.map(item => item.installment === submission.installment ? {...item, verifiedPaidMinor} : item);
    const updatedConversion = conversion?{...conversion,initialVerifiedAtMs:nowMs,contract:{...record,obligations}}:null;
    const activation = activatedConversionContract(updatedConversion,nowMs);
    const receiptContract = activation ?? record;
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
      planId: record.planId, paymentSchedule: record.price.paymentSchedule,
      contractStartsAtMs: receiptContract.startsAtMs, contractEndsAtMs: receiptContract.endsAtMs,
      paidAtMs: submission.paidAtMs, generatedAtMs: nowMs, amountMinor: submission.amountMinor,
      method: submission.method, reference: submission.reference || null, installment: submission.installment,
      totalAmountMinor, totalPaidMinor, remainingMinor: totalAmountMinor - totalPaidMinor,
      verifiedBy: uid, status: "approved", currency: "INR",
      storagePath: "private_subscription_receipts/" + submission.communityId + "/" + receiptNumber + ".pdf"
    };
    tx.set(receiptCounterRef, {value: nextNumber, updatedAt: FieldValue.serverTimestamp()});
    if (activation) writeConversionActivation({tx,db,ref:subscriptionRef,root,contract:activation,actorUid:uid,nowMs});
    else if(updatedConversion) tx.update(subscriptionRef,{conversion:updatedConversion,updatedBy:uid,updatedAt:FieldValue.serverTimestamp()});
    else tx.update(subscriptionRef, {obligations, updatedBy: uid, updatedAt: FieldValue.serverTimestamp()});
    tx.update(submissionRef, {status: "approved", reviewedBy: uid, reviewedAt: FieldValue.serverTimestamp(),
      receipt, ...(activation && activation.startsAtMs !== submission.contractStartsAtMs?{
        scheduledContractStartsAtMs:submission.contractStartsAtMs,contractStartsAtMs:activation.startsAtMs}:{}),
      updatedAt: FieldValue.serverTimestamp()});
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
      await file.save(await receiptPdf(result.receipt), {resumable: false, contentType: "application/pdf",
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
  // Render from the immutable approval snapshot, including for receipts issued with the old layout.
  // Preserve the originally stored PDF and receipt number; no financial state is changed.
  const bytes = await receiptPdf(submission.receipt);
  return {receiptNumber: submission.receipt.receiptNumber, contentBase64: bytes.toString("base64")};
}

module.exports = {reviewCommercialSubscriptionPaymentCore, getCommercialSubscriptionReceiptCore, receiptPdf};

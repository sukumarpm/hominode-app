"use strict";

const {FieldValue} = require("firebase-admin/firestore");
const {createHash} = require("node:crypto");
const {RegistrationError, verifiedPhoneAuth} = require("./register_resident");
const {normalizeCommunityId} = require("./tenant_management");
const {sendCanonicalNotification} = require("./notifications");
const {assignedPaymentSchedule} = require("./subscription_commercial_record");
const {paymentContract,pendingConversion}=require("./subscription_promotional_conversion");

const fail = (code, message) => { throw new RegistrationError(code, message); };
const hash = value => createHash("sha256").update(value).digest("hex");
const positive = value => Number.isSafeInteger(value) && value > 0;

async function requireAdminScope(db, uid, phoneNumber, communityId) {
  const snapshot = await db.collection("admins").doc(uid).get();
  const profile = snapshot.data();
  if (!snapshot.exists || profile?.uid !== uid || profile?.phoneNumber !== phoneNumber || profile?.isActive !== true) {
    fail("permission-denied", "An active Admin account is required.");
  }
  if (profile.role === "superAdmin") return profile;
  if (profile.role !== "admin" || !Array.isArray(profile.authorizedCommunityIds) ||
      !profile.authorizedCommunityIds.includes(communityId)) {
    fail("permission-denied", "You are not assigned to this community.");
  }
  return profile;
}

function validateSubmission(data, nowMs) {
  const allowed = ["communityId", "contractStartsAtMs", "installment", "amountMinor",
    "paidAtMs", "method", "reference", "proofStoragePath"];
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      Object.keys(data).some(key => !allowed.includes(key)) ||
      ["communityId", "contractStartsAtMs", "installment", "amountMinor", "paidAtMs", "method"].some(key => !Object.hasOwn(data, key))) {
    fail("invalid-argument", "Invalid subscription payment submission.");
  }
  const communityId = normalizeCommunityId(data.communityId);
  const reference = typeof data.reference === "string" ? data.reference.trim().toUpperCase() : "";
  const proofStoragePath = typeof data.proofStoragePath === "string" ? data.proofStoragePath.trim() : "";
  if (!communityId || communityId !== data.communityId || !positive(data.contractStartsAtMs) ||
      ![1, 2].includes(data.installment) || !positive(data.amountMinor) ||
      !positive(data.paidAtMs) || data.paidAtMs > nowMs ||
      !["upi", "bank_transfer"].includes(data.method) ||
      reference.length > 120 || (reference && !/^[A-Z0-9][A-Z0-9._/-]{2,119}$/.test(reference)) ||
      proofStoragePath.length > 500 ||
      (proofStoragePath && !proofStoragePath.startsWith("subscription-payment-proofs/" + communityId + "/"))) {
    fail("invalid-argument", "Enter valid payment details and a valid proof upload path.");
  }
  if (!reference && !proofStoragePath) fail("invalid-argument", "Add a transaction reference or upload payment proof.");
  return {...data, communityId, reference: reference || null, proofStoragePath: proofStoragePath || null};
}


async function notifyAdmin({db, messaging, recipientUid, communityId, eventId, title, message, eventType}) {
  const notificationId = hash("commercial-subscription-payment|" + eventId + "|" + recipientUid).slice(0, 48);
  const ref = db.collection("notifications").doc(notificationId);
  try {
    const existing = await ref.get();
    if (!existing.exists) {
      await ref.create({
        communityId, recipientId: recipientUid, audience: "admin", role: "admin", appId: "admin",
        type: "payment", priority: "high", title, message, sourceEntityId: eventId,
        data: {route: "subscription", eventType}, isRead: false,
        deliveryStatus: "pending", createdAt: FieldValue.serverTimestamp(),
      });
    } else if (["sent", "partial", "no_devices"].includes(existing.data()?.deliveryStatus)) {
      return;
    }
    const result = await sendCanonicalNotification({
      db, messaging, recipientUid, communityId, role: "admin", appId: "admin",
      notificationId, title, message, notificationData: {route: "subscription", eventType},
    });
    await ref.update({
      deliveryStatus: result.noDevices ? "no_devices" : result.failureCount === 0 ? "sent" :
        result.successCount > 0 ? "partial" : "failed",
      successCount: result.successCount, failureCount: result.failureCount,
      sentAt: FieldValue.serverTimestamp(),
    });
  } catch (error) {
    try {
      await ref.update({deliveryStatus: "failed", updatedAt: FieldValue.serverTimestamp()});
    } catch (updateError) {
      console.error("Subscription payment notification status update failed.", {
        notificationId, code: updateError?.code || "unknown",
      });
    }
    console.error("Subscription payment notification delivery failed.", {
      notificationId, code: error?.code || "unknown",
    });
  }
}

async function submitCommercialSubscriptionPaymentCore({db, auth, data, messaging, now = Date.now}) {
  const {uid, phoneNumber} = verifiedPhoneAuth(auth);
  const nowMs = now();
  const input = validateSubmission(data, nowMs);
  const subscriptionRef = db.collection("subscriptions").doc(input.communityId);
  const submissionId = hash([input.communityId, input.contractStartsAtMs, uid,
    input.installment, input.paidAtMs, input.amountMinor, input.reference || input.proofStoragePath].join("|"));
  const paymentRef = db.collection("subscriptionPaymentSubmissions").doc(submissionId);
  const eventRef = db.collection("subscriptionEvents").doc();
  const result = await db.runTransaction(async tx => {
    const [admin, existing, subscription, paymentConfig] = await Promise.all([
      tx.get(db.collection("admins").doc(uid)), tx.get(paymentRef), tx.get(subscriptionRef),
      tx.get(db.collection("subscriptionConfiguration").doc("paymentMethods")),
    ]);
    const profile = admin.data();
    if (!admin.exists || profile?.uid !== uid || profile?.phoneNumber !== phoneNumber ||
        profile?.role !== "admin" || profile?.isActive !== true ||
        !Array.isArray(profile.authorizedCommunityIds) || !profile.authorizedCommunityIds.includes(input.communityId)) {
      fail("permission-denied", "An active Community Admin assigned to this community is required.");
    }
    if (input.proofStoragePath && !input.proofStoragePath.startsWith("subscription-payment-proofs/" + input.communityId + "/" + uid + "/")) {
      fail("invalid-argument", "The proof must be uploaded to your assigned community payment folder.");
    }
    if (existing.exists) return {submissionId, status: existing.data().status, duplicate: true};
    const config = paymentConfig.data() || {};
    if (input.method === "upi" && config.upi?.enabled !== true ||
        input.method === "bank_transfer" && config.bank?.enabled !== true) {
      fail("failed-precondition", "This subscription payment method is not currently enabled.");
    }
    const root = subscription.data();
    const record = paymentContract(root);
    if (pendingConversion(root) && input.installment !== 1) fail("failed-precondition", "Only the first payment is accepted before conversion activates.");
    if (!subscription.exists || record?.schemaVersion !== 2 ||
        record.startsAtMs !== input.contractStartsAtMs || !Array.isArray(record.obligations)) {
      fail("failed-precondition", "The specified paid subscription contract is not current.");
    }
    try { assignedPaymentSchedule(record); }
    catch (e) { fail("failed-precondition", e.message); }
    const obligations = record.obligations.filter(item => item.installment === input.installment);
    if (obligations.length !== 1) fail("failed-precondition", "Installment not found.");
    const outstanding = obligations[0].amountMinor - (obligations[0].verifiedPaidMinor ?? 0);
    if (outstanding <= 0 || input.amountMinor !== outstanding) fail("failed-precondition", "Payment must equal the full outstanding scheduled payment amount. Partial payments and overpayments are not allowed.");
    tx.create(paymentRef, {...input, submissionId, submittedBy: uid, status: "pending",
      currency: "INR", createdAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp()});
    tx.create(eventRef, {communityId: input.communityId, subscriptionId: input.communityId,
      type: "commercial_payment_submitted", schemaVersion: 2, actorUid: uid, actorRole: "admin",
      submissionId, installment: input.installment, amountMinor: input.amountMinor,
      createdAt: FieldValue.serverTimestamp()});
    return {submissionId, status: "pending", duplicate: false};
  });
  if (messaging) {
    const admins = await db.collection("admins").where("authorizedCommunityIds", "array-contains", input.communityId).get();
    const recipients = admins.docs.filter(doc => doc.id !== uid && doc.data().uid === doc.id &&
      doc.data().role === "admin" && doc.data().isActive === true).map(doc => doc.id);
    await Promise.all(recipients.map(recipientUid => notifyAdmin({db, messaging, recipientUid,
      communityId: input.communityId, eventId: submissionId,
      title: "Subscription payment submitted",
      message: "A Community Admin submitted a subscription payment for review.",
      eventType: "subscription_payment_submitted"})));
  }
  return result;
}

async function listCommercialSubscriptionPaymentSubmissionsCore({db, auth, data}) {
  const {uid, phoneNumber} = verifiedPhoneAuth(auth);
  const communityId = normalizeCommunityId(data?.communityId);
  if (!communityId || communityId !== data.communityId) fail("invalid-argument", "Invalid community ID.");
  const profile = await requireAdminScope(db, uid, phoneNumber, communityId);
  const superAdmin = profile.role === "superAdmin";
  const query = await db.collection("subscriptionPaymentSubmissions")
    .where("communityId", "==", communityId).get();
  return query.docs.map(doc => ({...doc.data(), submissionId: doc.id}))
    .filter(item => superAdmin || item.submittedBy === uid || item.status === "pending");
}

module.exports = {validateSubmission, submitCommercialSubscriptionPaymentCore, notifyAdmin,
  listCommercialSubscriptionPaymentSubmissionsCore, requireAdminScope};

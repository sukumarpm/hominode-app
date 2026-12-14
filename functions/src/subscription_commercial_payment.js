"use strict";
const {createHash} = require("node:crypto");
const {FieldValue} = require("firebase-admin/firestore");
const {RegistrationError, verifiedPhoneAuth} = require("./register_resident");
const {normalizeCommunityId} = require("./tenant_management");
const {commercialPaymentState} = require("./subscription_commercial_record");

const fail = (code, message) => { throw new RegistrationError(code, message); };
const hash = value => createHash("sha256").update(value).digest("hex");
const positive = value => Number.isSafeInteger(value) && value > 0;
function validatePayment(data, nowMs) {
  const allowed = ["communityId", "contractStartsAtMs", "installment", "amountMinor",
    "paidAtMs", "method", "reference"];
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      Object.keys(data).some(key => !allowed.includes(key)) ||
      allowed.some(key => !Object.hasOwn(data, key))) {
    fail("invalid-argument", "Invalid subscription payment fields.");
  }
  const communityId = normalizeCommunityId(data.communityId);
  const reference = typeof data.reference === "string" ? data.reference.trim().toUpperCase() : "";
  if (!communityId || communityId !== data.communityId ||
      !positive(data.contractStartsAtMs) || ![1, 2].includes(data.installment) ||
      !positive(data.amountMinor) || !positive(data.paidAtMs) || data.paidAtMs > nowMs ||
      !["upi", "bank_transfer", "cash"].includes(data.method) ||
      !/^[A-Z0-9][A-Z0-9._/-]{2,119}$/.test(reference)) {
    fail("invalid-argument", "Enter a valid contract, installment, positive payment, date, method and reference.");
  }
  return {...data, communityId, reference};
}

// The reference identifies one Hominode receipt across communities and contracts.
// Cash requires a unique receipt reference; electronic payments use the verified
// bank transaction reference. One reference is allocated to one installment.
async function recordCommercialSubscriptionPaymentCore({db, auth, data, now = Date.now}) {
  const {uid, phoneNumber} = verifiedPhoneAuth(auth);
  const nowMs = now();
  const input = validatePayment(data, nowMs);
  const paymentId = hash(input.reference);
  const paymentRef = db.collection("subscriptionPayments").doc(paymentId);
  const subscriptionRef = db.collection("subscriptions").doc(input.communityId);
  const eventRef = db.collection("subscriptionEvents").doc();
  return db.runTransaction(async tx => {
    const admin = await tx.get(db.collection("admins").doc(uid));
    const profile = admin.data();
    if (!admin.exists || profile.uid !== uid || profile.phoneNumber !== phoneNumber ||
        profile.role !== "superAdmin" || profile.isActive !== true) {
      fail("permission-denied", "An active Super Admin is required.");
    }
    const existing = await tx.get(paymentRef);
    if (existing.exists) {
      const saved = existing.data();
      if (Object.keys(input).every(key => saved[key] === input[key])) {
        return {...saved.result, duplicate: true};
      }
      fail("already-exists", "This payment reference has already been recorded.");
    }
    const snapshot = await tx.get(subscriptionRef);
    const record = snapshot.data();
    if (!snapshot.exists || record.communityId !== input.communityId || record.schemaVersion !== 2 ||
        record.planId === "promotional" || record.startsAtMs !== input.contractStartsAtMs ||
        !Array.isArray(record.obligations)) {
      fail("failed-precondition", "The specified paid commercial contract is not current.");
    }
    // Validate all obligations before any write, including malformed records.
    const previousState = commercialPaymentState(record, nowMs);
    const matches = record.obligations.filter(item => item.installment === input.installment);
    if (matches.length !== 1) fail("failed-precondition", "Installment not found or invalid.");
    const obligation = matches[0];
    const outstanding = obligation.amountMinor - (obligation.verifiedPaidMinor ?? 0);
    if (input.amountMinor > outstanding) {
      fail("failed-precondition", "Payment exceeds the outstanding installment balance.");
    }
    const verifiedPaidMinor = (obligation.verifiedPaidMinor ?? 0) + input.amountMinor;
    const obligations = record.obligations.map(item => item.installment === input.installment ?
      {...item, verifiedPaidMinor} : item);
    const state = commercialPaymentState({...record, obligations}, nowMs);
    const result = {paymentId, communityId: input.communityId,
      contractStartsAtMs: input.contractStartsAtMs, installment: input.installment,
      verifiedPaidMinor, outstandingMinor: outstanding - input.amountMinor,
      paymentStatus: state.obligations.find(item => item.installment === input.installment).paymentStatus,
      restrictNewBills: state.restrictNewBills,
      restrictNewPaidFacilityBookings: state.restrictNewPaidFacilityBookings};
    const timestamp = FieldValue.serverTimestamp();
    tx.create(paymentRef, {...input, currency: "INR", paymentId,
      verifiedBy: uid, verifiedAt: timestamp, result});
    tx.update(subscriptionRef, {obligations, updatedBy: uid, updatedAt: timestamp});
    tx.create(eventRef, {communityId: input.communityId, subscriptionId: input.communityId,
      type: "commercial_payment_verified", schemaVersion: 2, actorUid: uid,
      actorRole: "superAdmin", paymentId, contractStartsAtMs: input.contractStartsAtMs,
      installment: input.installment, amountMinor: input.amountMinor,
      previous: {verifiedPaidMinor: obligation.verifiedPaidMinor ?? 0,
        restrictNewBills: previousState.restrictNewBills,
        restrictNewPaidFacilityBookings: previousState.restrictNewPaidFacilityBookings},
      current: result, createdAt: timestamp});
    return {...result, duplicate: false};
  });
}
module.exports = {validatePayment, recordCommercialSubscriptionPaymentCore};

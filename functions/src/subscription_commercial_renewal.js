"use strict";
const {FieldValue, Timestamp} = require("firebase-admin/firestore");
const {RegistrationError, verifiedPhoneAuth} = require("./register_resident");
const {normalizeCommunityId} = require("./tenant_management");
const {buildCommercialRecord, commercialPaymentState} = require("./subscription_commercial_record");

const fail = (code, message) => { throw new RegistrationError(code, message); };
function validateRenewal(data) {
  const keys = ["communityId", "contractStartsAtMs", "discountBps", "paymentSchedule"];
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      Object.keys(data).length !== keys.length || keys.some(k => !Object.hasOwn(data,k)) ||
      typeof data.communityId !== "string" || !data.communityId ||
      normalizeCommunityId(data.communityId) !== data.communityId ||
      !Number.isSafeInteger(data.contractStartsAtMs) || data.contractStartsAtMs <= 0 ||
      !Number.isSafeInteger(data.discountBps) || data.discountBps < 0 || data.discountBps > 10000 ||
      !["yearly","half-yearly"].includes(data.paymentSchedule)) {
    fail("invalid-argument","Invalid renewal request.");
  }
  return data;
}

// Early renewal freezes a quote, not an active entitlement. Activation is
// explicit at/after expiry; no scheduler or future-contract payment is enabled.
async function renewCommercialSubscriptionCore({db, auth, data, now = Date.now}) {
  const {uid,phoneNumber} = verifiedPhoneAuth(auth);
  const input = validateRenewal(data);
  const nowMs = now();
  const ref = db.collection("subscriptions").doc(input.communityId);
  const renewalRef = ref.collection("renewals").doc(String(input.contractStartsAtMs));
  const historyRef = ref.collection("contracts").doc(String(input.contractStartsAtMs));
  const eventRef = db.collection("subscriptionEvents").doc();
  return db.runTransaction(async tx => {
    const admin = await tx.get(db.collection("admins").doc(uid));
    const profile = admin.data();
    if (!admin.exists || profile.uid !== uid || profile.phoneNumber !== phoneNumber ||
        profile.role !== "superAdmin" || profile.isActive !== true)
      fail("permission-denied","An active Super Admin is required.");
    const snapshot = await tx.get(ref);
    const pending = await tx.get(renewalRef);
    const record = snapshot.data();
    const saved = pending.data();
    if (pending.exists && (saved.discountBps !== input.discountBps ||
        saved.paymentSchedule !== input.paymentSchedule))
      fail("already-exists","A renewal with different terms already exists.");
    if (pending.exists && saved.state === "activated")
      return {communityId:input.communityId,state:"activated",contract:saved.contract,duplicate:true};
    if (!snapshot.exists || record.communityId !== input.communityId ||
        record.schemaVersion !== 2 || !["essential","premium"].includes(record.planId) ||
        record.status !== "active" || record.startsAtMs !== input.contractStartsAtMs ||
        !Number.isSafeInteger(record.endsAtMs) || record.endsAtMs <= record.startsAtMs ||
        record.startsAt?.toMillis() !== record.startsAtMs ||
        record.endsAt?.toMillis() !== record.endsAtMs)
      fail("failed-precondition","A current active paid-plan contract is required.");
    if (record.renewalSettings) fail("failed-precondition","Use the current renewal configuration workflow.");
    const payment = commercialPaymentState(record,nowMs);
    if (payment.obligations.some(item => item.outstandingMinor > 0))
      fail("failed-precondition","Settle all current contract obligations before renewal.");
    let contract;
    if (pending.exists) {
      if (saved.state !== "prepared" || saved.contract.planId !== record.planId ||
          saved.contract.startsAtMs !== record.endsAtMs)
        fail("failed-precondition","Prepared renewal no longer matches the current contract.");
      contract = saved.contract;
    } else {
      const pricing = await tx.get(db.collection("subscriptionConfiguration").doc("commercialPricing"));
      if (!pricing.exists) fail("failed-precondition","Standard pricing is not configured.");
      try {
        contract = buildCommercialRecord({planId:record.planId,
          startsAtMs:Math.max(record.endsAtMs,nowMs),
          capacityOverrides:record.capacityOverrides ?? {},
          discountBps:input.discountBps,paymentSchedule:input.paymentSchedule},pricing.data());
      } catch(error) {
        if (error instanceof TypeError) fail("invalid-argument",error.message);
        throw error;
      }
    }
    const timestamp = FieldValue.serverTimestamp();
    if (nowMs < record.endsAtMs) {
      if (!pending.exists) {
        tx.create(renewalRef,{state:"prepared",contract,discountBps:input.discountBps,
          paymentSchedule:input.paymentSchedule,createdBy:uid,createdAt:timestamp});
        tx.create(eventRef,{communityId:input.communityId,subscriptionId:input.communityId,
          type:"commercial_renewal_prepared",actorUid:uid,actorRole:"superAdmin",
          schemaVersion:2,contractStartsAtMs:input.contractStartsAtMs,current:contract,createdAt:timestamp});
      }
      return {communityId:input.communityId,state:"prepared",contract,duplicate:pending.exists};
    }
    const history = await tx.get(historyRef);
    if (history.exists) fail("already-exists","Previous contract already archived.");
    // Carry forward the latest capacity overrides, even if changed after quote.
    const {resolveCommercialCapacity} = require("./subscription_commercial_plans");
    const overrides = record.capacityOverrides ?? {};
    contract = {...contract,capacityOverrides:overrides,limits:resolveCommercialCapacity(contract.planId,overrides)};
    // Prepared renewals retain their original contiguous start date. If activation
    // is delayed, the quoted contract must still be within its validity period.
    if (nowMs >= contract.endsAtMs) fail("failed-precondition","Prepared renewal has expired; manual review required.");
    tx.create(historyRef,record);
    tx.set(ref,{...contract,communityId:input.communityId,status:"active",
      startsAt:Timestamp.fromMillis(contract.startsAtMs),endsAt:Timestamp.fromMillis(contract.endsAtMs),
      createdAt:record.createdAt,createdBy:record.createdBy,updatedAt:timestamp,updatedBy:uid});
    tx.set(renewalRef,{state:"activated",contract,discountBps:input.discountBps,
      paymentSchedule:input.paymentSchedule,activatedAt:timestamp,activatedBy:uid},{merge:true});
    tx.create(eventRef,{communityId:input.communityId,subscriptionId:input.communityId,
      type:"commercial_renewal_activated",actorUid:uid,actorRole:"superAdmin",schemaVersion:2,
      contractStartsAtMs:input.contractStartsAtMs,current:contract,createdAt:timestamp});
    return {communityId:input.communityId,state:"activated",contract,duplicate:false};
  });
}
module.exports = {validateRenewal,renewCommercialSubscriptionCore};

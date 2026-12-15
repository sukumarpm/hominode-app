"use strict";

const {RegistrationError, verifiedPhoneAuth} = require("./register_resident");
const {normalizeCommunityId} = require("./tenant_management");
const {commercialPaymentState} = require("./subscription_commercial_record");

async function getCommercialSubscriptionDetailsCore({db, auth, data}) {
  const {uid, phoneNumber} = verifiedPhoneAuth(auth);
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      Object.keys(data).length !== 1 || typeof data.communityId !== "string") {
    throw new RegistrationError("invalid-argument", "A valid community ID is required.");
  }
  const communityId = normalizeCommunityId(data.communityId);
  if (!communityId || communityId !== data.communityId) {
    throw new RegistrationError("invalid-argument", "Enter a valid canonical community ID.");
  }
  const admin = await db.collection("admins").doc(uid).get();
  const profile = admin.data();
  if (!admin.exists || profile.uid !== uid || profile.phoneNumber !== phoneNumber ||
      profile.role !== "superAdmin" || profile.isActive !== true) {
    throw new RegistrationError("permission-denied", "An active Super Admin is required.");
  }
  const ref = db.collection("subscriptions").doc(communityId);
  const snapshot = await ref.get();
  if (!snapshot.exists || snapshot.data().schemaVersion !== 2) {
    throw new RegistrationError("failed-precondition", "A commercial subscription is required.");
  }
  const record = snapshot.data();
  const renewalRef = ref.collection("renewals").doc(String(record.startsAtMs));
  const renewalSnapshot = await renewalRef.get();
  const renewal = renewalSnapshot.exists ? renewalSnapshot.data() : null;
  const payment = commercialPaymentState(record);
  const obligations = payment.obligations.map(state => {
    const raw = record.obligations.find(item => item.installment === state.installment);
    return {...state, amountMinor: raw.amountMinor, verifiedPaidMinor: raw.verifiedPaidMinor ?? 0};
  });
  const pendingContract = renewal?.contract ?? null;
  return {
    communityId,
    planId: record.planId,
    status: record.status,
    contractStartsAtMs: record.startsAtMs,
    contractEndsAtMs: record.endsAtMs,
    price: record.price,
    obligations,
    renewal: renewal ? {
      state: renewal.state,
      discountBps: renewal.discountBps,
      paymentSchedule: renewal.paymentSchedule,
      contract: pendingContract ? {
        startsAtMs: pendingContract.startsAtMs,
        endsAtMs: pendingContract.endsAtMs,
        price: pendingContract.price,
        obligations: commercialPaymentState(pendingContract).obligations.map(state => {
          const raw = pendingContract.obligations.find(item => item.installment === state.installment);
          return {...state, amountMinor: raw.amountMinor, verifiedPaidMinor: raw.verifiedPaidMinor ?? 0};
        }),
      } : null,
    } : null,
  };
}

module.exports = {getCommercialSubscriptionDetailsCore};

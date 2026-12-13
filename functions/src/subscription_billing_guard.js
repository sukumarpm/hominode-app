"use strict";
const {RegistrationError} = require("./register_resident");
const {commercialPaymentState} = require("./subscription_commercial_record");

// Only commercial subscriptions are subject to the new payment policy.
// Read inside the issuance transaction so a concurrent extension/payment
// cannot race a stale entitlement check. Existing liabilities are untouched.
async function requireNewBillGeneration(db, transaction, communityId, nowMs = Date.now()) {
  const snapshot = await transaction.get(db.collection("subscriptions").doc(communityId));
  if (!snapshot.exists) return;
  const record = snapshot.data();
  if (record.schemaVersion !== 2) return;
  const state = commercialPaymentState(record, nowMs);
  if (state.restrictNewBills) {
    throw new RegistrationError("failed-precondition", "Subscription payment overdue. New bill generation is temporarily restricted.");
  }
  if (record.status !== "active" || !Number.isSafeInteger(record.startsAtMs) ||
      nowMs < record.startsAtMs ||
      (record.planId !== "promotional" &&
        (!Number.isSafeInteger(record.endsAtMs) || nowMs >= record.endsAtMs))) {
    throw new RegistrationError("failed-precondition", "An active subscription contract is required for new bill generation.");
  }
}
module.exports = {requireNewBillGeneration};

"use strict";
const {RegistrationError} = require("./register_resident");
const {resolveCommercialCapacity} = require("./subscription_commercial_plans");
const collections = Object.freeze({
  maxBuildings: ["buildings"], maxUnits: ["flats"], maxFacilities: ["amenities"],
  maxParkingSlots: ["parkingSlots"], maxStaffVendors: ["staff", "vendors", "securityStaff"],
});

// Only positive additions consume capacity. Existing over-limit records
// remain intact; reductions and edits without growth are permitted.
async function requireCommunityCapacity(db, tx, communityId, additions) {
  const subscription = await tx.get(db.collection("subscriptions").doc(communityId));
  if (!subscription.exists || subscription.data().schemaVersion !== 2) return;
  const record = subscription.data();
  const limits = resolveCommercialCapacity(record.planId, record.capacityOverrides);
  for (const [key, delta] of Object.entries(additions)) {
    if (!Object.hasOwn(collections, key) || !Number.isSafeInteger(delta)) {
      throw new RegistrationError("internal", "Invalid capacity operation.");
    }
    if (delta <= 0 || limits[key] === null) continue;
    let count = 0;
    for (const collection of collections[key]) {
      const snapshot = await tx.get(db.collection(collection).where("communityId", "==", communityId));
      count += snapshot.size;
    }
    if (count + delta > limits[key]) {
      throw new RegistrationError("resource-exhausted",
        "Community subscription capacity reached (" + key + "). Contact your Super Admin.");
    }
  }
}
module.exports = {requireCommunityCapacity};

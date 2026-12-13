"use strict";

const {FieldValue, Timestamp} = require("firebase-admin/firestore");
const {RegistrationError, verifiedPhoneAuth} = require("./register_resident");
const {normalizeCommunityId} = require("./tenant_management");
const {buildCommercialRecord} = require("./subscription_commercial_record");

// Internal core: do not expose as callable until resolver and legacy write
// guards support schemaVersion 2. Existing subscriptions cannot be replaced.
async function assignCommercialSubscriptionCore({db, auth, data}) {
  const {uid} = verifiedPhoneAuth(auth);
  const allowed = new Set(["communityId", "planId", "startsAtMs",
    "capacityOverrides", "discountBps", "paymentSchedule"]);
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      Object.keys(data).some((key) => !allowed.has(key))) {
    throw new RegistrationError("invalid-argument", "Unsupported subscription assignment field.");
  }
  const {communityId: rawId, ...input} = data;
  const communityId = normalizeCommunityId(rawId);
  if (!communityId || communityId !== String(rawId ?? "").trim()) {
    throw new RegistrationError("invalid-argument", "Enter a valid canonical community ID.");
  }
  const ref = db.collection("subscriptions").doc(communityId);
  const eventRef = db.collection("subscriptionEvents").doc();
  const pricingRef = db.collection("subscriptionConfiguration").doc("commercialPricing");
  return db.runTransaction(async (tx) => {
    const admin = await tx.get(db.collection("admins").doc(uid));
    const profile = admin.data();
    if (!admin.exists || profile?.uid !== uid || profile?.role !== "superAdmin" ||
        profile?.isActive !== true) {
      throw new RegistrationError("permission-denied", "An active superAdmin profile is required.");
    }
    const community = await tx.get(db.collection("communities").doc(communityId));
    if (!community.exists) {
      throw new RegistrationError("not-found", "Community was not found.");
    }
    const existing = await tx.get(ref);
    if (existing.exists) {
      throw new RegistrationError("already-exists", "Existing subscriptions require explicit migration or renewal.");
    }
    const pricing = input.planId === "promotional" ? null : await tx.get(pricingRef);
    if (input.planId !== "promotional" && !pricing?.exists) {
      throw new RegistrationError("failed-precondition", "Standard subscription pricing is not configured.");
    }
    let record;
    try {
      record = buildCommercialRecord(input, pricing?.data());
    } catch (error) {
      if (!(error instanceof TypeError)) throw error;
      throw new RegistrationError("invalid-argument", error.message);
    }
    const subscription = {
      ...record, communityId, status: "active",
      startsAt: Timestamp.fromMillis(record.startsAtMs),
      endsAt: record.endsAtMs === null ? null : Timestamp.fromMillis(record.endsAtMs),
      createdAt: FieldValue.serverTimestamp(), createdBy: uid,
      updatedAt: FieldValue.serverTimestamp(), updatedBy: uid,
    };
    tx.create(ref, subscription);
    tx.create(eventRef, {
      communityId, subscriptionId: communityId, type: "commercial_subscription_created",
      actorUid: uid, actorRole: "superAdmin", previous: null,
      current: record, schemaVersion: 2, createdAt: FieldValue.serverTimestamp(),
    });
    return {communityId, ...record, status: "active"};
  });
}

async function updateCommercialCapacityCore({db,auth,data}) {
  const {uid,phoneNumber}=verifiedPhoneAuth(auth);
  const {validateCapacityOverrides,resolveCommercialCapacity}=require("./subscription_commercial_plans");
  if (!data || typeof data!=="object" || Array.isArray(data) ||
      Object.keys(data).some(k=>!["communityId","capacityOverrides"].includes(k)) ||
      !Object.hasOwn(data,"capacityOverrides")) {
    throw new RegistrationError("invalid-argument","Invalid capacity update.");
  }
  const communityId=normalizeCommunityId(data.communityId);
  if (!communityId || communityId!==data.communityId)
    throw new RegistrationError("invalid-argument","Invalid community ID.");
  let overrides;
  try { overrides=validateCapacityOverrides(data.capacityOverrides); }
  catch(error){throw new RegistrationError("invalid-argument",error.message);}
  return db.runTransaction(async tx=>{
    const admin=await tx.get(db.collection("admins").doc(uid));
    const p=admin.data();
    if (!admin.exists || p.uid!==uid || p.phoneNumber!==phoneNumber || p.role!=="superAdmin" || p.isActive!==true)
      throw new RegistrationError("permission-denied","An active Super Admin is required.");
    const ref=db.collection("subscriptions").doc(communityId);
    const snapshot=await tx.get(ref);
    if (!snapshot.exists || snapshot.data().schemaVersion!==2)
      throw new RegistrationError("failed-precondition","A commercial subscription is required.");
    const previous=snapshot.data();
    const limits=resolveCommercialCapacity(previous.planId,overrides);
    tx.update(ref,{capacityOverrides:overrides,limits,updatedAt:FieldValue.serverTimestamp(),updatedBy:uid});
    tx.create(db.collection("subscriptionEvents").doc(),{
      communityId,subscriptionId:communityId,type:"commercial_capacity_updated",
      actorUid:uid,actorRole:"superAdmin",schemaVersion:2,
      previous:previous.capacityOverrides??{},current:overrides,createdAt:FieldValue.serverTimestamp()
    });
    return {communityId,capacityOverrides:overrides,limits};
  });
}
module.exports = {assignCommercialSubscriptionCore,updateCommercialCapacityCore};

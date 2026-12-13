"use strict";
const {FieldValue} = require("firebase-admin/firestore");
const {RegistrationError} = require("./register_resident");
const {requireOperationalAdmin} = require("./resident_identity");
const {requireCommunityCapacity} = require("./subscription_capacity_guard");

const invalid = message => {throw new RegistrationError("invalid-argument", message);};
const text = (v, required = false) => {
  if (typeof v !== "string" || (required && !v.trim())) invalid("Invalid facility text.");
  return v.trim();
};
const id = v => {
  const s = text(v, true);
  if (s.includes("/") || s === "." || s === "..") invalid("Invalid document ID.");
  return s;
};
const price = v => {
  if (typeof v !== "number" || !Number.isFinite(v) || v < 0) invalid("Invalid facility price.");
  return v;
};
const bool = v => {
  if (typeof v !== "boolean") invalid("Invalid facility boolean.");
  return v;
};
const strings = v => {
  if (!Array.isArray(v)) invalid("Invalid facility list.");
  return v.map(x => text(x, true));
};
function validateFacilityCreation(data) {
  if (!data || typeof data !== "object" || Array.isArray(data)) invalid("Invalid facility request.");
  const allowed = new Set(["communityId","buildingId","name","type","description","iconName",
    "imageUrl","images","isFree","isAvailable","pricingMode","pricePerDay","ownerPricePerDay",
    "tenantPricePerDay","timeSlots","maxCapacity","allowMultipleBookings","bookingDurations",
    "hasSubscriptionPackages","subscriptionPackages"]);
  if (Object.keys(data).some(k => !allowed.has(k))) invalid("Unsupported facility field.");
  const communityId = id(data.communityId), buildingId = id(data.buildingId);
  const isFree = bool(data.isFree), mode = data.pricingMode ?? (isFree ? "free" : "flat");
  if (!["free","flat","resident_type"].includes(mode) || (mode === "free") !== isFree) invalid("Invalid pricing mode.");
  const fields = {name:text(data.name,true), type:text(data.type,true), isFree,
    isAvailable:bool(data.isAvailable), pricingMode:mode, pricePerDay:price(data.pricePerDay),
    timeSlots:strings(data.timeSlots ?? []), bookingDurations:strings(data.bookingDurations ?? ["1 hour"]),
    maxCapacity:data.maxCapacity ?? 1, allowMultipleBookings:bool(data.allowMultipleBookings ?? false),
    hasSubscriptionPackages:bool(data.hasSubscriptionPackages ?? false)};
  if (!Number.isSafeInteger(fields.maxCapacity) || fields.maxCapacity < 1 || !fields.bookingDurations.length) invalid("Invalid facility capacity or duration.");
  if (mode !== "flat" && fields.pricePerDay !== 0) invalid("Invalid base price.");
  for (const k of ["ownerPricePerDay","tenantPricePerDay"]) {
    if (mode === "resident_type" || Object.hasOwn(data,k)) fields[k] = price(data[k]);
  }
  for (const k of ["description","iconName","imageUrl"]) if (Object.hasOwn(data,k)) fields[k] = text(data[k]);
  if (fields.imageUrl) {
    let url;
    try {url = new URL(fields.imageUrl);} catch (_) {invalid("Invalid image URL.");}
    if (!["http:","https:"].includes(url.protocol) || !url.hostname) invalid("Invalid image URL.");
  }
  // Managed images must be uploaded after the facility exists, as today.
  if (Object.hasOwn(data,"images")) {
    if (!Array.isArray(data.images) || data.images.length) invalid("Upload managed images after facility creation.");
    fields.images = [];
  }
  const packages = data.subscriptionPackages ?? {};
  if (!packages || typeof packages !== "object" || Array.isArray(packages)) invalid("Invalid facility packages.");
  fields.subscriptionPackages = Object.fromEntries(Object.entries(packages).map(([k,v]) => [text(k,true),price(v)]));
  return {communityId,buildingId,fields};
}
async function createFacilityCore({db,auth,data}) {
  const {communityId,buildingId,fields} = validateFacilityCreation(data);
  const ref = db.collection("amenities").doc();
  return db.runTransaction(async tx => {
    const actor = await requireOperationalAdmin(db,auth,communityId,tx);
    const building = await tx.get(db.collection("buildings").doc(buildingId));
    if (!building.exists || building.data().communityId !== communityId)
      throw new RegistrationError("permission-denied","Building is outside the selected community.");
    await requireCommunityCapacity(db,tx,communityId,{maxFacilities:1});
    const admin = (await tx.get(db.collection("admins").doc(actor.uid))).data() || {};
    const name = typeof admin.name === "string" ? admin.name : "";
    const b = building.data();
    tx.create(ref,{...fields,communityId,buildingId,buildingName:b.buildingName || b.name || buildingId,
      adminId:actor.uid,authorId:actor.uid,adminName:name,authorName:name,
      adminEmail:admin.email || "",organization:admin.organization || "",
      createdAt:FieldValue.serverTimestamp(),updatedAt:FieldValue.serverTimestamp()});
    return {amenityId:ref.id};
  });
}
module.exports = {createFacilityCore,validateFacilityCreation};

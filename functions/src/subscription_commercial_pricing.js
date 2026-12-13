"use strict";
const {FieldValue} = require("firebase-admin/firestore");
const {RegistrationError, verifiedPhoneAuth} = require("./register_resident");
const {calculateCommercialPrice} = require("./subscription_commercial_plans");

const DEFAULT_PRICING = Object.freeze({
  annualPricesMinor: Object.freeze({essential: 718800, premium: 1078800}),
  halfYearlySurchargeBps: 1000,
});
function validatePricing(data) {
  const invalid = () => { throw new RegistrationError("invalid-argument", "Provide positive annual prices in paise and a surcharge from 0 to 10000 basis points."); };
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      Object.keys(data).sort().join(",") !== "annualPricesMinor,halfYearlySurchargeBps") invalid();
  const prices = data.annualPricesMinor;
  if (!prices || typeof prices !== "object" || Array.isArray(prices) ||
      Object.keys(prices).sort().join(",") !== "essential,premium") invalid();
  const surcharge = data.halfYearlySurchargeBps;
  if (!Number.isSafeInteger(surcharge) || surcharge < 0 || surcharge > 10000) invalid();
  for (const planId of ["essential", "premium"]) {
    if (!Number.isSafeInteger(prices[planId]) || prices[planId] <= 0) invalid();
    try {
      calculateCommercialPrice({planId, annualPriceMinor: prices[planId],
        halfYearlySurchargeBps: surcharge, paymentSchedule: "half-yearly"});
    } catch (error) { if (error instanceof TypeError) invalid(); throw error; }
  }
  return {annualPricesMinor: {essential: prices.essential, premium: prices.premium},
    halfYearlySurchargeBps: surcharge};
}
async function requireSuperAdmin(tx, db, auth) {
  const {uid, phoneNumber} = verifiedPhoneAuth(auth);
  const snapshot = await tx.get(db.collection("admins").doc(uid));
  const profile = snapshot.data();
  if (!snapshot.exists || profile.uid !== uid || profile.phoneNumber !== phoneNumber ||
      profile.role !== "superAdmin" || profile.isActive !== true) {
    throw new RegistrationError("permission-denied", "An active Super Admin is required.");
  }
  return uid;
}
function pricingFields(record) {
  return validatePricing({annualPricesMinor: record.annualPricesMinor,
    halfYearlySurchargeBps: record.halfYearlySurchargeBps});
}
async function getCommercialPricingCore({db, auth}) {
  return db.runTransaction(async tx => {
    await requireSuperAdmin(tx, db, auth);
    const snapshot = await tx.get(db.collection("subscriptionConfiguration").doc("commercialPricing"));
    return {...(snapshot.exists ? pricingFields(snapshot.data()) : DEFAULT_PRICING),
      configured: snapshot.exists};
  });
}
async function updateCommercialPricingCore({db, auth, data}) {
  return db.runTransaction(async tx => {
    const uid = await requireSuperAdmin(tx, db, auth);
    const current = validatePricing(data);
    const ref = db.collection("subscriptionConfiguration").doc("commercialPricing");
    const snapshot = await tx.get(ref);
    const previous = snapshot.exists ? pricingFields(snapshot.data()) : null;
    if (previous && previous.annualPricesMinor.essential === current.annualPricesMinor.essential &&
        previous.annualPricesMinor.premium === current.annualPricesMinor.premium &&
        previous.halfYearlySurchargeBps === current.halfYearlySurchargeBps) {
      return {...current, configured: true};
    }
    const now = FieldValue.serverTimestamp();
    tx.set(ref, {...current, updatedAt: now, updatedBy: uid,
      ...(!snapshot.exists ? {createdAt: now, createdBy: uid} : {})}, {merge: true});
    tx.create(ref.collection("history").doc(), {previous, current, actorUid: uid,
      actorRole: "superAdmin", createdAt: now});
    return {...current, configured: true};
  });
}
module.exports = {DEFAULT_PRICING, validatePricing, getCommercialPricingCore, updateCommercialPricingCore};

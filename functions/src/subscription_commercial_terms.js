"use strict";
const {FieldValue} = require("firebase-admin/firestore");
const {createHash} = require("node:crypto");
const {RegistrationError, verifiedPhoneAuth} = require("./register_resident");
const {normalizeCommunityId} = require("./tenant_management");
const {buildCommercialRecord, commercialPaymentState} = require("./subscription_commercial_record");
const fail = (code, message) => { throw new RegistrationError(code, message); };

function identity(auth, data, keys) {
  const actor = verifiedPhoneAuth(auth);
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      Object.keys(data).some(k => !keys.includes(k)) ||
      typeof data.communityId !== "string" || !data.communityId ||
      normalizeCommunityId(data.communityId) !== data.communityId ||
      !Number.isSafeInteger(data.contractStartsAtMs) || data.contractStartsAtMs <= 0)
    fail("invalid-argument", "Invalid current contract request.");
  return actor;
}
async function authorize(tx, db, actor) {
  const snap = await tx.get(db.collection("admins").doc(actor.uid));
  const p = snap.data();
  if (!snap.exists || p?.uid !== actor.uid || p.phoneNumber !== actor.phoneNumber ||
      p.role !== "superAdmin" || p.isActive !== true)
    fail("permission-denied", "An active Super Admin is required.");
}
function current(snap, data, nowMs) {
  const r = snap.data();
  if (!snap.exists || r.communityId !== data.communityId || r.schemaVersion !== 2 ||
      !["essential", "premium"].includes(r.planId) || r.status !== "active" ||
      r.startsAtMs !== data.contractStartsAtMs || !Number.isSafeInteger(r.endsAtMs) ||
      nowMs >= r.endsAtMs || nowMs < r.startsAtMs ||
      r.startsAt?.toMillis() !== r.startsAtMs || r.endsAt?.toMillis() !== r.endsAtMs)
    fail("failed-precondition", "A current active, unexpired paid-plan contract is required.");
  return r;
}
function quoteKey(value) { return createHash("sha256").update(JSON.stringify(value)).digest("hex"); }

async function editCommercialSubscriptionTermsCore({db, auth, data, now = Date.now}) {
  const actor = identity(auth, data, ["communityId", "contractStartsAtMs", "discountBps", "paymentSchedule", "deadlines", "mode", "quoteToken"]);
  if (!["preview", "save"].includes(data.mode) ||
      !Number.isSafeInteger(data.discountBps) || data.discountBps < 0 || data.discountBps > 10000 ||
      !["yearly", "half-yearly"].includes(data.paymentSchedule) ||
      !Array.isArray(data.deadlines) || data.deadlines.length !== (data.paymentSchedule === "yearly" ? 1 : 2) ||
      data.deadlines.some(v => v !== null && (!Number.isSafeInteger(v) || v <= 0)) ||
      (data.mode === "save" && typeof data.quoteToken !== "string"))
    fail("invalid-argument", "Enter a valid discount, payment schedule and installment deadlines.");
  const ref = db.collection("subscriptions").doc(data.communityId);
  const renewalRef = ref.collection("renewals").doc(String(data.contractStartsAtMs));
  const nowMs = now();
  return db.runTransaction(async tx => {
    await authorize(tx, db, actor);
    const r = current(await tx.get(ref), data, nowMs);
    const renewal = await tx.get(renewalRef);
    if (renewal.exists) fail("failed-precondition", "Cancel the prepared renewal before editing current terms.");
    commercialPaymentState(r, nowMs);
    if (r.obligations.some(o => (o.verifiedPaidMinor ?? 0) !== 0 || (o.sentReminderStages ?? []).length))
      fail("failed-precondition", "Current terms cannot be edited after verified payments or sent payment reminders.");
    for (const collection of ["subscriptionPaymentSubmissions", "subscriptionPayments"]) {
      const rows = await tx.get(db.collection(collection).where("communityId", "==", data.communityId));
      if (rows.docs.some(doc => doc.data().contractStartsAtMs === r.startsAtMs))
        fail("failed-precondition", "Current terms cannot be edited after any payment submission or payment record.");
    }
    // Keep the current contract's annual price. Only a new half-yearly schedule
    // needs the current standard surcharge; an existing schedule keeps its rate.
    let surcharge = r.price.surchargeBps ?? 0;
    if (data.paymentSchedule === "half-yearly" && r.price.paymentSchedule !== "half-yearly") {
      const pricing = await tx.get(db.collection("subscriptionConfiguration").doc("commercialPricing"));
      if (!pricing.exists || !Number.isSafeInteger(pricing.data().halfYearlySurchargeBps))
        fail("failed-precondition", "Half-yearly surcharge is not configured.");
      surcharge = pricing.data().halfYearlySurchargeBps;
    }
    let proposed;
    try {
      proposed = buildCommercialRecord({planId:r.planId, startsAtMs:r.startsAtMs,
        capacityOverrides:r.capacityOverrides ?? {}, discountBps:data.discountBps,
        paymentSchedule:data.paymentSchedule}, {annualPricesMinor:{[r.planId]:r.price.annualPriceMinor},halfYearlySurchargeBps:surcharge});
    } catch(e) { if (e instanceof TypeError) fail("invalid-argument", e.message); throw e; }
    if (proposed.endsAtMs !== r.endsAtMs) fail("failed-precondition", "Current contract dates do not match the commercial calendar.");
    const obligations = proposed.obligations.map((o,i) => {
      const old = r.obligations.find(item => item.installment === o.installment);
      const original = old?.originalDueAtMs ?? o.originalDueAtMs;
      const previousDue = old?.extendedDueAtMs ?? original;
      const due = data.deadlines[i] ?? previousDue;
      if (due < previousDue || due < original || due >= r.endsAtMs ||
          (o.amountMinor > 0 && due <= nowMs))
        fail("invalid-argument", "Installment " + o.installment + " deadline must not shorten the existing deadline, must be before contract expiry, and must be in the future for an unpaid amount.");
      return {...o, originalDueAtMs:original, extendedDueAtMs:due > original ? due : null};
    });
    const effective = obligations.map(o => o.extendedDueAtMs ?? o.originalDueAtMs);
    if (effective.length === 2 && effective[1] <= effective[0])
      fail("invalid-argument", "The second installment deadline must follow the first.");
    const next = {price:proposed.price, obligations};
    const previous = {price:r.price, obligations:r.obligations};
    const quoteToken = quoteKey({communityId:r.communityId, startsAtMs:r.startsAtMs, previous, next});
    if (data.mode === "preview") return {...next, quoteToken};
    if (data.quoteToken !== quoteToken) fail("failed-precondition", "The contract or quote changed. Preview again before saving.");
    const timestamp = FieldValue.serverTimestamp();
    tx.update(ref, {...next, updatedAt:timestamp, updatedBy:actor.uid});
    tx.create(db.collection("subscriptionEvents").doc(), {communityId:r.communityId, subscriptionId:r.communityId,
      schemaVersion:2, type:"commercial_subscription_terms_updated", actorUid:actor.uid, actorRole:"superAdmin",
      contractStartsAtMs:r.startsAtMs, previous, current:next, createdAt:timestamp});
    return {...next, saved:true};
  });
}

async function cancelCommercialSubscriptionRenewalCore({db, auth, data, now = Date.now}) {
  const actor = identity(auth, data, ["communityId", "contractStartsAtMs"]);
  const ref = db.collection("subscriptions").doc(data.communityId);
  const renewalRef = ref.collection("renewals").doc(String(data.contractStartsAtMs));
  const nowMs = now();
  return db.runTransaction(async tx => {
    await authorize(tx, db, actor);
    const r = current(await tx.get(ref), data, nowMs);
    const snap = await tx.get(renewalRef);
    const renewal = snap.data();
    if (!snap.exists) return {cancelled:true, duplicate:true};
    if (renewal.state !== "prepared" || renewal.contract?.startsAtMs !== r.endsAtMs)
      fail("failed-precondition", "Only an unactivated renewal matching the current contract can be cancelled.");
    // Retain the cancelled quote in the audit event; free the preparation slot.
    tx.create(db.collection("subscriptionEvents").doc(), {communityId:r.communityId, subscriptionId:r.communityId,
      schemaVersion:2, type:"commercial_renewal_cancelled", actorUid:actor.uid, actorRole:"superAdmin",
      contractStartsAtMs:r.startsAtMs, previous:renewal, createdAt:FieldValue.serverTimestamp()});
    tx.delete(renewalRef);
    return {cancelled:true};
  });
}
module.exports = {editCommercialSubscriptionTermsCore, cancelCommercialSubscriptionRenewalCore};

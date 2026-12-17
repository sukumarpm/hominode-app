"use strict";
const {FieldValue, Timestamp} = require("firebase-admin/firestore");
const {createHash} = require("node:crypto");
const {RegistrationError, verifiedPhoneAuth} = require("./register_resident");
const {normalizeCommunityId} = require("./tenant_management");
const {buildCommercialRecord, commercialPaymentState, assignedPaymentSchedule} = require("./subscription_commercial_record");
const fail = (code,message) => {throw new RegistrationError(code,message);};
const validTerms = s => s && ["manual","automatic"].includes(s.mode) &&
  Number.isSafeInteger(s.discountBps) && s.discountBps >= 0 && s.discountBps <= 10000 &&
  ["yearly","half-yearly"].includes(s.paymentSchedule);
function renewalQuote(record, pricing, settings, nowMs) {
  if (!validTerms(settings)) fail("invalid-argument","Invalid renewal settings.");
  const startsAtMs = Math.max(record.endsAtMs,settings.configuredAtMs ?? nowMs);
  const contract = buildCommercialRecord({planId:record.planId,startsAtMs,
    capacityOverrides:record.capacityOverrides ?? {},discountBps:settings.discountBps,
    paymentSchedule:settings.paymentSchedule},pricing);
  const quoteToken = createHash("sha256").update(JSON.stringify({communityId:record.communityId,
    currentStart:record.startsAtMs,mode:settings.mode,contract})).digest("hex");
  return {contract,quoteToken};
}
async function transact({db,communityId,input,actor,nowMs,automatic=false}) {
  const ref = db.collection("subscriptions").doc(communityId);
  return db.runTransaction(async tx => {
    if (!automatic) {
      const admin = await tx.get(db.collection("admins").doc(actor.uid));
      const p = admin.data();
      if (!admin.exists || p?.uid !== actor.uid || p.phoneNumber !== actor.phoneNumber ||
          p.role !== "superAdmin" || p.isActive !== true)
        fail("permission-denied","An active Super Admin is required.");
    }
    const snap = await tx.get(ref), r = snap.data();
    if (!snap.exists || r?.communityId !== communityId || r.schemaVersion !== 2 ||
        !["essential","premium"].includes(r.planId) || r.status !== "active" ||
        !Number.isSafeInteger(r.startsAtMs) || !Number.isSafeInteger(r.endsAtMs) ||
        r.startsAtMs >= r.endsAtMs || r.startsAtMs > nowMs ||
        r.startsAt?.toMillis() !== r.startsAtMs || r.endsAt?.toMillis() !== r.endsAtMs ||
        r.startsAtMs !== input.contractStartsAtMs) {
      if (automatic) return {state:"skipped"};
      fail("failed-precondition","A current active paid-plan contract is required. Refresh the subscription.");
    }
    const stored = r.renewalSettings;
    const configured = validTerms(stored) && stored.contractStartsAtMs === r.startsAtMs &&
      Number.isSafeInteger(stored.configuredAtMs);
    if (automatic && (!configured || stored.mode !== "automatic" || nowMs < r.endsAtMs)) return {state:"skipped"};
    assignedPaymentSchedule(r);
    const payment = commercialPaymentState(r,nowMs);
    const outstandingMinor = payment.obligations.reduce((n,o)=>n+o.outstandingMinor,0);
    if (automatic && outstandingMinor > 0) return {state:"blocked"};
    const renewalRef = ref.collection("renewals").doc(String(r.startsAtMs));
    const prior = await tx.get(renewalRef);
    const legacy = prior.data();
    if (prior.exists && legacy?.state !== "prepared") {
      if (automatic) return {state:"skipped"};
      fail("failed-precondition","Existing renewal state requires manual review.");
    }
    const defaults = configured ? stored : {mode:"manual",discountBps:legacy?.discountBps ?? r.price.discountBps,
      paymentSchedule:legacy?.paymentSchedule ?? r.price.paymentSchedule};
    let settings = defaults;
    if (["preview","save"].includes(input.action)) {
      settings = {mode:input.mode,discountBps:input.discountBps,paymentSchedule:input.paymentSchedule,
        configuredAtMs:configured ? stored.configuredAtMs : nowMs};
    }
    const pricing = await tx.get(db.collection("subscriptionConfiguration").doc("commercialPricing"));
    if (!pricing.exists) fail("failed-precondition","Standard pricing is not configured.");
    const quote = renewalQuote(r,pricing.data(),settings,nowMs);
    const result = {settings:{mode:settings.mode,discountBps:settings.discountBps,paymentSchedule:settings.paymentSchedule},
      configured, outstandingMinor, ...quote};
    if (input.action === "get" || input.action === "preview") return result;
    const timestamp = FieldValue.serverTimestamp();
    const eventRef = db.collection("subscriptionEvents").doc();
    if (input.action === "save") {
      if (nowMs >= quote.contract.endsAtMs) fail("failed-precondition","The proposed renewal period has already ended. Manual review required.");
      const next = {...settings,contractStartsAtMs:r.startsAtMs,updatedBy:actor.uid};
      tx.update(ref,{renewalSettings:next,updatedAt:timestamp,updatedBy:actor.uid});
      if (prior.exists) tx.delete(renewalRef);
      tx.create(eventRef,{communityId,subscriptionId:communityId,schemaVersion:2,type:"commercial_renewal_settings_updated",
        actorUid:actor.uid,actorRole:"superAdmin",contractStartsAtMs:r.startsAtMs,
        previous:stored ?? null,previousPreparedRenewal:legacy ?? null,current:next,createdAt:timestamp});
      return {...result,configured:true};
    }
    if (!configured || (!automatic && stored.mode !== "manual"))
      fail("failed-precondition","Save manual renewal settings before activation.");
    if (nowMs < r.endsAtMs) fail("failed-precondition","The current contract has not expired.");
    if (outstandingMinor > 0) fail("failed-precondition","Settle all current contract obligations before activation.");
    if (nowMs >= quote.contract.endsAtMs) fail("failed-precondition","The proposed renewal period has already ended. Manual review required.");
    if (!automatic && input.quoteToken !== quote.quoteToken)
      fail("failed-precondition","Renewal pricing or capacity changed. Refresh the quote before activating.");
    const historyRef = ref.collection("contracts").doc(String(r.startsAtMs));
    const history = await tx.get(historyRef);
    if (history.exists) fail("already-exists","Previous contract already archived.");
    const contract = quote.contract;
    const uid = automatic ? "system" : actor.uid;
    const nextSettings = stored.mode === "automatic" ? {...stored,contractStartsAtMs:contract.startsAtMs,
      configuredAtMs:nowMs} : null;
    tx.create(historyRef,r);
    tx.set(ref,{...contract,communityId,status:"active",
      startsAt:Timestamp.fromMillis(contract.startsAtMs),endsAt:Timestamp.fromMillis(contract.endsAtMs),
      createdAt:r.createdAt,createdBy:r.createdBy,updatedAt:timestamp,updatedBy:uid,
      ...(nextSettings ? {renewalSettings:nextSettings} : {})});
    tx.set(renewalRef,{state:"activated",contract,mode:stored.mode,discountBps:stored.discountBps,
      paymentSchedule:stored.paymentSchedule,activatedAt:timestamp,activatedBy:uid});
    tx.create(eventRef,{communityId,subscriptionId:communityId,type:"commercial_renewal_activated",
      actorUid:uid,actorRole:automatic?"system":"superAdmin",schemaVersion:2,
      contractStartsAtMs:r.startsAtMs,current:contract,createdAt:timestamp});
    return {state:"activated",contract};
  });
}
async function configureCommercialSubscriptionRenewalCore({db,auth,data,now=Date.now}) {
  const actor = verifiedPhoneAuth(auth);
  const base = ["communityId","contractStartsAtMs","action"];
  const allowed = data?.action === "save" || data?.action === "preview" ?
    [...base,"mode","discountBps","paymentSchedule"] : data?.action === "activate" ? [...base,"quoteToken"] : base;
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      !["get","preview","save","activate"].includes(data.action) ||
      Object.keys(data).length !== allowed.length || allowed.some(k=>!Object.hasOwn(data,k)) ||
      typeof data.communityId !== "string" || !data.communityId || normalizeCommunityId(data.communityId)!==data.communityId ||
      !Number.isSafeInteger(data.contractStartsAtMs) || data.contractStartsAtMs<=0 ||
      (["save","preview"].includes(data.action) && !validTerms(data)) ||
      (data.action==="activate" && typeof data.quoteToken!=="string"))
    fail("invalid-argument","Invalid renewal request.");
  return transact({db,communityId:data.communityId,input:data,actor,nowMs:now()});
}
async function runAutomaticCommercialRenewalsCore({db,logger,now=Date.now}) {
  const nowMs=now();
  const query=db.collection("subscriptions").where("renewalSettings.mode","==","automatic");
  let cursor=null, activated=0, failed=0;
  do {
    const page=await (cursor ? query.startAfter(cursor).limit(100) : query.limit(100)).get();
    for (const doc of page.docs) {
      const r=doc.data();
      if (r.status!=="active" || !(r.endsAtMs<=nowMs)) continue;
      try {
        const result=await transact({db,communityId:doc.id,input:{action:"activate",contractStartsAtMs:r.startsAtMs},nowMs,automatic:true});
        if(result.state==="activated") activated++;
      } catch(error) {failed++; logger?.error("Automatic subscription renewal failed",{communityId:doc.id,message:error.message});}
    }
    cursor=page.docs.length===100 ? page.docs[99] : null;
  } while(cursor);
  return {activated,failed};
}
module.exports={configureCommercialSubscriptionRenewalCore,runAutomaticCommercialRenewalsCore,renewalQuote};

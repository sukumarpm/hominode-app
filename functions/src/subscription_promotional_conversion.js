"use strict";
const {createHash}=require("node:crypto");
const {FieldValue,Timestamp}=require("firebase-admin/firestore");
const {RegistrationError,verifiedPhoneAuth}=require("./register_resident");
const {normalizeCommunityId}=require("./tenant_management");
const {buildCommercialRecord,addIndiaMonths,assignedPaymentSchedule}=require("./subscription_commercial_record");
const fail=(code,message)=>{throw new RegistrationError(code,message);};
const indiaMidnight=ms=>Math.floor((ms+19800000)/86400000)*86400000-19800000;
const minimumConversionStart=ms=>addIndiaMonths(indiaMidnight(ms),3);

function pendingConversion(root) {
  if(root?.schemaVersion!==2||root.planId!=="promotional"||root.status!=="active"||
      root.conversion?.state!=="scheduled")return null;
  const c=root.conversion;
  if(!["essential","premium"].includes(c.contract?.planId)||c.contract.schemaVersion!==2||
      c.contract.startsAtMs!==c.effectiveAtMs||!Number.isSafeInteger(c.effectiveAtMs))return null;
  return c;
}
function paymentContract(root) {
  if(root?.schemaVersion!==2)return null;
  return root.planId==="promotional"?pendingConversion(root)?.contract??null:root;
}
function conversionReady(c,nowMs) {
  if(!c||nowMs<c.effectiveAtMs)return false;
  assignedPaymentSchedule(c.contract);
  const first=c.contract.obligations.find(o=>o.installment===1);
  return !!first&&first.amountMinor===(first.verifiedPaidMinor??0)&&
    (first.amountMinor===0||Number.isSafeInteger(c.initialVerifiedAtMs)&&c.initialVerifiedAtMs<=nowMs);
}
// Early payment leaves the advertised service term unchanged. A late verification
// begins a full paid year at verification; the second due date moves with it.
function activatedConversionContract(c,nowMs) {
  if(!conversionReady(c,nowMs))return null;
  const start=Math.max(c.effectiveAtMs,c.initialVerifiedAtMs??c.effectiveAtMs);
  const contract=c.contract;
  if(start===contract.startsAtMs)return contract;
  return {...contract,startsAtMs:start,endsAtMs:addIndiaMonths(start,12),
    obligations:contract.obligations.map(o=>o.installment===1?o:
      {...o,originalDueAtMs:addIndiaMonths(start,6),extendedDueAtMs:null,sentReminderStages:[]})};
}
// Caller must finish all transaction reads before invoking this writer.
function writeConversionActivation({tx,db,ref,root,contract,actorUid,nowMs}) {
  const {conversion,...previous}=root;
  const timestamp=FieldValue.serverTimestamp();
  tx.create(ref.collection("contracts").doc(String(root.startsAtMs)),{...previous,archivedAt:timestamp});
  tx.set(ref,{...contract,communityId:ref.id,status:"active",
    startsAt:Timestamp.fromMillis(contract.startsAtMs),endsAt:Timestamp.fromMillis(contract.endsAtMs),
    createdAt:root.createdAt??timestamp,createdBy:root.createdBy??actorUid,
    updatedAt:timestamp,updatedBy:actorUid});
  tx.create(db.collection("subscriptionEvents").doc(),{communityId:ref.id,subscriptionId:ref.id,
    type:"promotional_conversion_activated",schemaVersion:2,actorUid,
    actorRole:actorUid==="system"?"system":"superAdmin",previous:root.planId,
    scheduledStartAtMs:conversion.effectiveAtMs,current:contract,activatedAtMs:nowMs,createdAt:timestamp});
}
async function activateScheduledConversionIfReady({db,ref,nowMs}) {
  return db.runTransaction(async tx=>{
    const snap=await tx.get(ref);const root=snap.data();
    const contract=activatedConversionContract(pendingConversion(root),nowMs);
    if(!contract)return false;
    writeConversionActivation({tx,db,ref,root,contract,actorUid:"system",nowMs});
    return true;
  });
}
async function configurePromotionalConversionCore({db,auth,data,messaging,now=Date.now}) {
  const {uid,phoneNumber}=verifiedPhoneAuth(auth);
  if(!data||typeof data!=="object"||Array.isArray(data)||
      !["get","preview","save"].includes(data.action)||
      Object.keys(data).some(k=>!["communityId","action","planId","startsAtMs","discountBps","paymentSchedule","quoteToken"].includes(k)))
    fail("invalid-argument","Invalid promotional conversion request.");
  const communityId=normalizeCommunityId(data.communityId);
  if(!communityId||communityId!==data.communityId)fail("invalid-argument","Invalid community ID.");
  const nowMs=now(),minimumStartAtMs=minimumConversionStart(nowMs);
  const ref=db.collection("subscriptions").doc(communityId);
  const result=await db.runTransaction(async tx=>{
    const [admin,snap]=await Promise.all([tx.get(db.collection("admins").doc(uid)),tx.get(ref)]);
    const p=admin.data();
    if(!admin.exists||p?.uid!==uid||p.phoneNumber!==phoneNumber||p.role!=="superAdmin"||p.isActive!==true)
      fail("permission-denied","An active Super Admin is required.");
    const root=snap.data();
    if(!snap.exists||root?.schemaVersion!==2||root.planId!=="promotional"||root.status!=="active"||!Number.isSafeInteger(root.startsAtMs)||root.startsAtMs>nowMs)
      fail("failed-precondition","An active Promotional subscription is required.");
    const existing=pendingConversion(root);
    if(data.action==="get")return {minimumStartAtMs,conversion:existing};
    if(root.conversion)fail("failed-precondition","A conversion is already scheduled. Refresh the subscription.");
    if(!["essential","premium"].includes(data.planId)||!Number.isSafeInteger(data.startsAtMs)||
        data.startsAtMs<minimumStartAtMs||indiaMidnight(data.startsAtMs)!==data.startsAtMs||
        data.startsAtMs>=Date.UTC(9998,0,1))fail("invalid-argument","Choose a paid plan and a date at least three calendar months ahead (India time).");
    const pricing=await tx.get(db.collection("subscriptionConfiguration").doc("commercialPricing"));
    if(!pricing.exists)fail("failed-precondition","Standard subscription pricing is not configured.");
    let contract;
    try {contract=buildCommercialRecord({planId:data.planId,startsAtMs:data.startsAtMs,
      discountBps:data.discountBps,paymentSchedule:data.paymentSchedule,
      capacityOverrides:root.capacityOverrides??{}},pricing.data());}
    catch(e){fail("invalid-argument",e.message);}
    const quoteToken=createHash("sha256").update(JSON.stringify({communityId,promotionStart:root.startsAtMs,contract})).digest("hex");
    if(data.action==="preview")return {minimumStartAtMs,contract,quoteToken};
    if(data.quoteToken!==quoteToken)fail("failed-precondition","Conversion terms have changed. Preview again.");
    const conversion={state:"scheduled",effectiveAtMs:contract.startsAtMs,scheduledAtMs:nowMs,
      scheduledBy:uid,initialVerifiedAtMs:null,contract};
    tx.update(ref,{conversion,updatedAt:FieldValue.serverTimestamp(),updatedBy:uid});
    tx.create(db.collection("subscriptionEvents").doc(),{communityId,subscriptionId:communityId,
      type:"promotional_conversion_scheduled",schemaVersion:2,actorUid:uid,actorRole:"superAdmin",
      current:conversion,createdAt:FieldValue.serverTimestamp()});
    return {minimumStartAtMs,conversion};
  });
  if(data.action==="save"&&messaging) {
    try {
      const {notifyCommunityAdmins}=require("./subscription_commercial_reminders");
      const date=new Date(result.conversion.effectiveAtMs).toLocaleDateString("en-IN",{timeZone:"Asia/Kolkata"});
      await notifyCommunityAdmins({db,messaging,communityId,eventId:"promotional-conversion|"+result.conversion.effectiveAtMs,
        title:"Scheduled Hominode subscription conversion",
        message:"Your free access continues until "+date+" and the initial subscription payment is verified. Review your new payment schedule in Subscription."});
    } catch(error){console.error("Promotional conversion notification failed.",{communityId,code:error?.code||"unknown"});}
  }
  return result;
}
module.exports={minimumConversionStart,pendingConversion,paymentContract,conversionReady,activatedConversionContract,
  writeConversionActivation,activateScheduledConversionIfReady,configurePromotionalConversionCore};

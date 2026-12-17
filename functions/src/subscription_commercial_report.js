"use strict";
const {RegistrationError,verifiedPhoneAuth}=require("./register_resident");
const {commercialPaymentState,assignedPaymentSchedule}=require("./subscription_commercial_record");
const {pendingConversion}=require("./subscription_promotional_conversion");
const millis=v=>Number.isSafeInteger(v)&&v>0?v:null;
function buildSubscriptionReportRow(communityId,community,record,nowMs){
  const base={communityId,communityName:typeof community?.name==="string"&&community.name.trim()?community.name:communityId,
    planId:record?.planId??null,status:record?.status??null,
    startsAtMs:millis(record?.startsAtMs??record?.startsAt?.toMillis?.()),
    endsAtMs:millis(record?.endsAtMs??record?.endsAt?.toMillis?.()),
    renewalMode:null,paymentSchedule:null,totalMinor:null,verifiedPaidMinor:null,outstandingMinor:null,overdueMinor:null,obligations:[]};
  if(!record)return {...base,recordType:"unassigned"};
  if(record.schemaVersion!==2)return {...base,recordType:"legacy"};
  try{
    if(record.communityId!==communityId||!["promotional","essential","premium"].includes(record.planId))throw TypeError("Invalid subscription");
    const paymentSchedule=assignedPaymentSchedule(record);
    const state=commercialPaymentState(record,nowMs);
    const obligations=state.obligations.map(o=>{
      const raw=record.obligations.find(x=>x.installment===o.installment);
      return {installment:o.installment,amountMinor:raw.amountMinor,verifiedPaidMinor:raw.verifiedPaidMinor??0,
        outstandingMinor:o.outstandingMinor,dueAtMs:o.dueAtMs,originalDueAtMs:raw.originalDueAtMs,
        extendedDueAtMs:raw.extendedDueAtMs??null,overdue:o.overdue,paymentStatus:o.paymentStatus};
    });
    const settings=record.renewalSettings;
    const renewalMode=record.planId==="promotional"?null:
      settings?.mode==="automatic"&&settings.contractStartsAtMs===record.startsAtMs?"automatic":"manual";
    return {...base,recordType:"commercial",renewalMode,paymentSchedule,totalMinor:record.price.totalMinor,
      verifiedPaidMinor:obligations.reduce((n,o)=>n+o.verifiedPaidMinor,0),
      outstandingMinor:obligations.reduce((n,o)=>n+o.outstandingMinor,0),
      overdueMinor:obligations.reduce((n,o)=>n+(o.overdue?o.outstandingMinor:0),0),obligations};
  }catch(error){
    return {...base,recordType:"invalid"};
  }
}
async function getCommercialSubscriptionReportCore({db,auth,data,now=Date.now}){
  const {uid,phoneNumber}=verifiedPhoneAuth(auth);
  if(!data||typeof data!=="object"||Array.isArray(data)||Object.keys(data).length)
    throw new RegistrationError("invalid-argument","Unsupported report request.");
  const admin=await db.collection("admins").doc(uid).get();
  const p=admin.data();
  if(!admin.exists||p?.uid!==uid||p.phoneNumber!==phoneNumber||p.role!=="superAdmin"||p.isActive!==true)
    throw new RegistrationError("permission-denied","An active Super Admin is required.");
  const nowMs=now();
  const [communities,subscriptions]=await Promise.all([
    db.collection("communities").select("name").get(),
    db.collection("subscriptions").get(),
  ]);
  const names=new Map(communities.docs.map(d=>[d.id,d.data()]));
  const records=new Map(subscriptions.docs.map(d=>[d.id,d.data()]));
  // Include orphan subscription records too, rather than losing their balances.
  const ids=new Set([...names.keys(),...records.keys()]);
  const conversionDues=[];
  const rows=[...ids].map(id=>{
    const root=records.get(id),current=buildSubscriptionReportRow(id,names.get(id),root,nowMs);
    const conversion=pendingConversion(root);
    if(!conversion)return current;
    const pending=buildSubscriptionReportRow(id,names.get(id),{...conversion.contract,communityId:id,status:"conversion_scheduled"},nowMs);
    // Only the initial payment is payable before conversion activates. Keep
    // the current free contract out of future-contract collection totals.
    conversionDues.push({...pending,renewalMode:null,obligations:pending.obligations.filter(o=>o.installment===1)});
    return {...current,conversionPlanId:conversion.contract.planId,conversionEffectiveAtMs:conversion.effectiveAtMs};
  }).sort((a,b)=>a.communityName.localeCompare(b.communityName)||a.communityId.localeCompare(b.communityId));
  return {asOfMs:nowMs,rows,conversionDues};
}
module.exports={getCommercialSubscriptionReportCore,buildSubscriptionReportRow};

"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const {Timestamp} = require("firebase-admin/firestore");
const {buildCommercialRecord} = require("../src/subscription_commercial_record");
const {editCommercialSubscriptionTermsCore: edit, cancelCommercialSubscriptionRenewalCore: cancel} = require("../src/subscription_commercial_terms");
const start = Date.parse("2027-01-01T00:00:00+05:30"), day = 86400000;
const auth = {uid:"sa",token:{phone_number:"+919876543210",firebase:{sign_in_provider:"phone"}}};
const communityId = "GREEN-WAVE", path = "subscriptions/" + communityId;
const input = {communityId,contractStartsAtMs:start,discountBps:0,paymentSchedule:"yearly",deadlines:[start+30*day]};
function fixture() {
  const pricing = {annualPricesMinor:{premium:1078800},halfYearlySurchargeBps:1000};
  const contract = buildCommercialRecord({planId:"premium",startsAtMs:start,discountBps:10000,paymentSchedule:"yearly",capacityOverrides:{maxUnits:500}},pricing);
  const original = {...contract,communityId,status:"active",startsAt:Timestamp.fromMillis(start),endsAt:Timestamp.fromMillis(contract.endsAtMs)};
  const docs = new Map([[path,original],["admins/sa",{uid:"sa",role:"superAdmin",isActive:true,phoneNumber:auth.token.phone_number}],["subscriptionConfiguration/commercialPricing",pricing]]);
  let seq=0;
  const collection = name => ({doc(id){const key=name+"/"+(id??"event-"+(++seq));return {path:key,collection:child=>collection(key+"/"+child)};},
    where(field,op,value){return {query:name,field,value};}});
  const snap = key => ({exists:docs.has(key),data:()=>docs.get(key)});
  const db={collection,async runTransaction(fn){
    const writes=[];
    const result=await fn({
      async get(ref){assert.equal(writes.length,0);return ref.query ? {docs:[...docs.keys()].filter(k=>k.startsWith(ref.query+"/") && docs.get(k)[ref.field]===ref.value).map(snap)} : snap(ref.path);},
      update(ref,data){writes.push(()=>docs.set(ref.path,{...docs.get(ref.path),...data}));},
      create(ref,data){writes.push(()=>{assert.ok(!docs.has(ref.path));docs.set(ref.path,data);});},
      delete(ref){writes.push(()=>docs.delete(ref.path));}
    });for(const write of writes)write();return result;
  }};
  return {db,docs,original,sub:()=>docs.get(path),renewalPath:path+"/renewals/"+start,
    events:()=>[...docs].filter(([k])=>k.startsWith("subscriptionEvents/")).map(([,v])=>v)};
}
const run=(f,changes={})=>edit({db:f.db,auth,data:{...input,mode:"preview",...changes},now:()=>start+day});
test("preview is read only; save preserves dates, limits, annual price and audits terms",async()=>{
  const f=fixture();const quote=await run(f);
  assert.equal(quote.price.totalMinor,1078800);
  assert.equal(f.sub(),f.original);assert.equal(f.events().length,0);
  assert.equal(quote.obligations[0].extendedDueAtMs,input.deadlines[0]);
  assert.equal((await run(f,{mode:"save",quoteToken:quote.quoteToken})).saved,true);
  assert.equal(f.sub().price.totalMinor,1078800);assert.equal(f.sub().endsAtMs,f.original.endsAtMs);
  assert.deepEqual(f.sub().limits,f.original.limits);assert.equal(f.events()[0].type,"commercial_subscription_terms_updated");
  await assert.rejects(run(f,{mode:"save",quoteToken:quote.quoteToken}),{code:"failed-precondition"});
});
test("half-yearly preview uses frozen annual price and configured surcharge",async()=>{
  const f=fixture();const quote=await run(f,{paymentSchedule:"half-yearly",deadlines:[start+30*day,null]});
  assert.equal(quote.price.totalMinor,1186680);assert.equal(quote.obligations.length,2);
});
test("past deadlines, payments, reminders, stale contracts and non-Super Admin cannot edit",async()=>{
  const f=fixture();
  await assert.rejects(run(f,{deadlines:[null]}),{code:"invalid-argument"});
  await assert.rejects(run(f,{contractStartsAtMs:start-1}),{code:"failed-precondition"});
  f.docs.set("subscriptionPaymentSubmissions/test",{communityId,contractStartsAtMs:start,status:"rejected"});
  await assert.rejects(run(f),{code:"failed-precondition"});
  f.docs.delete("subscriptionPaymentSubmissions/test");
  f.docs.set(path,{...f.original,obligations:[{...f.original.obligations[0],sentReminderStages:[0]}]});
  await assert.rejects(run(f),{code:"failed-precondition"});
  f.docs.set("admins/sa",{...f.docs.get("admins/sa"),role:"admin"});
  await assert.rejects(run(f),{code:"permission-denied"});
  assert.equal(f.events().length,0);
});
test("cancel prepared renewal preserves current contract and audits quote; activated renewal is blocked",async()=>{
  const f=fixture();const renewal={state:"prepared",contract:{startsAtMs:f.original.endsAtMs}};
  f.docs.set(f.renewalPath,renewal);
  await assert.rejects(run(f),{code:"failed-precondition"});
  const doCancel=()=>cancel({db:f.db,auth,data:{communityId,contractStartsAtMs:start},now:()=>start+day});
  assert.equal((await doCancel()).cancelled,true);assert.equal(f.sub(),f.original);
  assert.deepEqual(f.events()[0].previous,renewal);assert.equal((await doCancel()).duplicate,true);
  f.docs.set(f.renewalPath,{...renewal,state:"activated"});
  await assert.rejects(doCancel(),{code:"failed-precondition"});
});

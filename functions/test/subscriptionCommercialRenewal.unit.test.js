"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const {Timestamp} = require("firebase-admin/firestore");
const {buildCommercialRecord, addIndiaMonths} = require("../src/subscription_commercial_record");
const {renewCommercialSubscriptionCore: renew} = require("../src/subscription_commercial_renewal");

const start = Date.parse("2027-01-01T00:00:00+05:30");
const end = addIndiaMonths(start,12);
const day = 86400000;
const auth = {uid:"admin",token:{phone_number:"+919876543210",firebase:{sign_in_provider:"phone"}}};
const pricing = {annualPricesMinor:{essential:718800,premium:1078800},halfYearlySurchargeBps:1000};
const input = {communityId:"GREEN-WAVE",contractStartsAtMs:start,discountBps:1000,paymentSchedule:"half-yearly"};
const path = "subscriptions/GREEN-WAVE";
function fixture({planId="premium",paid=true,status="active",role="superAdmin",active=true,phone=auth.token.phone_number,schemaVersion=2}={}) {
  const contract=buildCommercialRecord({planId,startsAtMs:start,capacityOverrides:{maxUnits:500},
    paymentSchedule:planId==="promotional"?"none":"yearly"},pricing);
  if(paid) for(const item of contract.obligations) item.verifiedPaidMinor=item.amountMinor;
  const original={...contract,communityId:"GREEN-WAVE",schemaVersion,status,
    startsAt:Timestamp.fromMillis(start),endsAt:contract.endsAtMs===null?null:Timestamp.fromMillis(contract.endsAtMs),
    createdAt:Timestamp.fromMillis(start),createdBy:"admin"};
  const docs=new Map([["admins/admin",{uid:"admin",role,isActive:active,phoneNumber:phone}],
    [path,original],["subscriptionConfiguration/commercialPricing",pricing],
    ["subscriptionPayments/old",{contractStartsAtMs:start,amountMinor:1078800}]]);
  let seq=0;
  const collection=name=>({doc(id){const key=name+"/"+(id??"event-"+(++seq));
    return {path:key,collection:child=>collection(key+"/"+child)};}});
  const db={collection,async runTransaction(fn){
    const writes=[];
    const result=await fn({
      async get(ref){assert.equal(writes.length,0,"reads must precede writes");
        return {exists:docs.has(ref.path),data:()=>docs.get(ref.path)};},
      create(ref,data){writes.push(()=>{assert.equal(docs.has(ref.path),false);docs.set(ref.path,data);});},
      set(ref,data,options){writes.push(()=>docs.set(ref.path,options?.merge?{...docs.get(ref.path),...data}:data));},
    });
    for(const write of writes)write();
    return result;
  }};
  return {db,docs,original,sub:()=>docs.get(path),
    pending:()=>docs.get(path+"/renewals/"+start),
    history:()=>docs.get(path+"/contracts/"+start),
    events:()=>[...docs].filter(([key])=>key.startsWith("subscriptionEvents/")).map(([,value])=>value)};
}
const run=(f,time=end-day,changes={},identity=auth)=>renew({db:f.db,auth:identity,data:{...input,...changes},now:()=>time});
test("early renewal preserves the active contract and freezes pricing and dates",async()=>{
  const f=fixture();
  const result=await run(f);
  assert.equal(result.state,"prepared");
  assert.equal(result.contract.startsAtMs,end);
  assert.equal(result.contract.endsAtMs,addIndiaMonths(end,12));
  assert.equal(result.contract.price.discountMinor,107880);
  assert.equal(result.contract.price.totalMinor,1068012);
  assert.deepEqual(result.contract.price.installmentsMinor,[534006,534006]);
  assert.equal(result.contract.obligations[0].originalDueAtMs,end);
  assert.equal(result.contract.obligations[1].originalDueAtMs,addIndiaMonths(end,6));
  assert.deepEqual(f.sub(),f.original);
  assert.equal(f.history(),undefined);
  assert.equal(f.events()[0].type,"commercial_renewal_prepared");
});
test("at expiry activates frozen terms, archives original contract and carries latest capacity",async()=>{
  const f=fixture();
  const prepared=await run(f);
  f.docs.set("subscriptionConfiguration/commercialPricing",{annualPricesMinor:{essential:900000,premium:1500000},halfYearlySurchargeBps:2000});
  const current={...f.sub(),capacityOverrides:{maxUnits:700}};
  f.docs.set(path,current);
  const activated=await run(f,end);
  assert.equal(activated.state,"activated");
  assert.deepEqual(activated.contract.price,prepared.contract.price);
  assert.deepEqual(f.history(),current);
  assert.equal(f.sub().startsAt.toMillis(),end);
  assert.equal(f.sub().endsAt.toMillis(),addIndiaMonths(end,12));
  assert.equal(f.sub().limits.maxUnits,700);
  assert.equal(f.sub().obligations[0].verifiedPaidMinor,0);
  assert.equal(f.docs.get("subscriptionPayments/old").amountMinor,1078800);
  assert.equal(f.events().length,2);
  assert.equal(f.events()[1].type,"commercial_renewal_activated");
});
test("identical prepare and activation retries are idempotent; changed terms rejected",async()=>{
  const f=fixture();
  const first=await run(f);
  assert.deepEqual(await run(f),{...first,duplicate:true});
  await assert.rejects(run(f,end-day,{discountBps:2000}),{code:"already-exists"});
  const activation=await run(f,end);
  assert.deepEqual(await run(f,end+day),{...activation,duplicate:true});
  assert.equal(f.events().length,2);
});
test("unprepared expired renewal begins at the actual renewal time",async()=>{
  const f=fixture();
  const result=await run(f,end+day,{paymentSchedule:"yearly",discountBps:0});
  assert.equal(result.state,"activated");
  assert.equal(result.contract.startsAtMs,end+day);
  assert.equal(result.contract.endsAtMs,addIndiaMonths(end+day,12));
  assert.equal(result.contract.price.totalMinor,1078800);
  assert.deepEqual(f.history(),f.original);
});
test("outstanding obligations prevent both early and expired renewal",async()=>{
  const f=fixture({paid:false});
  for(const time of [end-day,end]) await assert.rejects(run(f,time),{code:"failed-precondition"});
  assert.equal(f.pending(),undefined);
  assert.equal(f.history(),undefined);
  assert.equal(f.events().length,0);
  assert.deepEqual(f.sub(),f.original);
});
test("stale, promotional, legacy and suspended contracts cannot renew",async()=>{
  for(const config of [{planId:"promotional"},{schemaVersion:1},{status:"suspended"}]){
    const f=fixture(config);
    await assert.rejects(run(f),{code:"failed-precondition"});
    assert.equal(f.events().length,0);
  }
  await assert.rejects(run(fixture(),end-day,{contractStartsAtMs:start-1}),{code:"failed-precondition"});
});
test("authorization requires active Super Admin with matching phone",async()=>{
  for(const config of [{role:"admin"},{active:false},{phone:"+919999999999"}]){
    const f=fixture(config);
    await assert.rejects(run(f),{code:"permission-denied"});
    assert.equal(f.events().length,0);
  }
  await assert.rejects(run(fixture(),end-day,{},null),{code:"unauthenticated"});
});
test("invalid renewal terms and missing pricing fail without writes",async()=>{
  const f=fixture();
  for(const changes of [{discountBps:-1},{discountBps:10001},{discountBps:1.5},{paymentSchedule:"monthly"},{planId:"essential"},{annualPriceMinor:1}]){
    await assert.rejects(run(f,end-day,changes),{code:"invalid-argument"});
  }
  f.docs.delete("subscriptionConfiguration/commercialPricing");
  await assert.rejects(run(f),{code:"failed-precondition"});
  assert.equal(f.events().length,0);
});
test("expired prepared renewal cannot activate beyond its quoted validity",async()=>{
  const f=fixture();
  await run(f);
  await assert.rejects(run(f,addIndiaMonths(end,12)),{code:"failed-precondition"});
  assert.equal(f.pending().state,"prepared");
  assert.equal(f.history(),undefined);
  assert.deepEqual(f.sub(),f.original);
  assert.equal(f.events().length,1);
});

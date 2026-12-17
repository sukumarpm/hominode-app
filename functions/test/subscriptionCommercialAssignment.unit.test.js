"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const {assignCommercialSubscriptionCore} = require("../src/subscription_commercial_assignment");
const auth = {uid:"super", token:{phone_number:"+919876543210",firebase:{sign_in_provider:"phone"}}};
const start = Date.parse("2026-12-17T00:00:00+05:30");
const now = () => start + 3600000;
const input = {communityId:"GREEN-WAVE",planId:"premium",startsAtMs:start,
  capacityOverrides:{maxUnits:500},discountBps:1000,paymentSchedule:"half-yearly"};
const pricing = {annualPricesMinor:{essential:718800,premium:1078800},halfYearlySurchargeBps:500};
function fixture({existing=null,role="superAdmin",active=true,phone=auth.token.phone_number,community=true,configured=true}={}) {
  const docs = new Map([
    ["admins/super",{uid:"super",phoneNumber:phone,role,isActive:active}],
    ...(community?[["communities/GREEN-WAVE",{name:"Green Wave"}]]:[]),
    ...(existing?[["subscriptions/GREEN-WAVE",existing]]:[]),
    ...(configured?[["subscriptionConfiguration/commercialPricing",pricing]]:[]),
  ]);
  const db={collection(name){return {doc(id="event"){return {path:name+"/"+id};}};},
    async runTransaction(fn){const writes=[];const result=await fn({
      async get(ref){return {exists:docs.has(ref.path),data:()=>docs.get(ref.path)};},
      create(ref,value){assert.equal(docs.has(ref.path),false);writes.push([ref.path,value]);}
    });for(const [path,value] of writes)docs.set(path,value);return result;}};
  return {docs,request:(data,identity=auth)=>assignCommercialSubscriptionCore({db,auth:identity,data,now})};
}
const preview=(f,extra={})=>f.request({...input,...extra,mode:"preview"});
const save=(f,q,extra={})=>f.request({...input,...extra,mode:"save",quoteToken:q.quoteToken});

test("paid preview uses central price, freezes discount and surcharge, saves once with audit",async()=>{
  const f=fixture(), q=await preview(f);
  assert.equal(q.price.totalMinor,1019466);
  assert.deepEqual(q.price.installmentsMinor,[509733,509733]);
  assert.equal(q.endsAtMs,Date.parse("2027-12-17T00:00:00+05:30"));
  assert.equal(q.obligations[1].originalDueAtMs,Date.parse("2027-06-17T00:00:00+05:30"));
  assert.equal(q.limits.maxUnits,500);
  assert.equal(f.docs.has("subscriptions/GREEN-WAVE"),false);
  await save(f,q);
  const stored=f.docs.get("subscriptions/GREEN-WAVE");
  assert.equal(stored.status,"active");
  assert.deepEqual(stored.price,q.price);
  assert.equal(stored.startsAt.toMillis(),start);
  assert.equal(f.docs.get("subscriptionEvents/event").type,"commercial_subscription_created");
  await assert.rejects(save(f,q),{code:"already-exists"});
});
test("promotional assignment is free, non-expiring and does not require configured price",async()=>{
  const f=fixture({configured:false});const promo={planId:"promotional",paymentSchedule:"none",discountBps:0};
  const q=await preview(f,promo);
  assert.equal(q.price.totalMinor,0);assert.equal(q.endsAtMs,null);assert.deepEqual(q.obligations,[]);
  assert.equal(q.limits.maxAdminMobileDevices,2);await save(f,q,promo);
  assert.equal(f.docs.get("subscriptions/GREEN-WAVE").endsAt,null);
});
test("existing subscriptions and non-Super Admin identities cannot be assigned",async()=>{
  for(const existing of [{schemaVersion:1},{schemaVersion:2,planId:"promotional"},{schemaVersion:2,planId:"premium"}])
    await assert.rejects(preview(fixture({existing})),{code:"already-exists"});
  for(const config of [{role:"admin"},{active:false},{phone:"+919999999999"}])
    await assert.rejects(preview(fixture(config)),{code:"permission-denied"});
  await assert.rejects(fixture().request({...input,mode:"preview"},null),{code:"unauthenticated"});
  await assert.rejects(preview(fixture({community:false})),{code:"not-found"});
});
test("invalid start, arbitrary pricing, absent configured pricing and missing preview are rejected",async()=>{
  const f=fixture();
  for(const startsAtMs of [start-86400000,start+1])
    await assert.rejects(preview(f,{startsAtMs}),{code:"invalid-argument"});
  await assert.rejects(preview(f,{annualPriceMinor:1}),{code:"invalid-argument"});
  await assert.rejects(preview(fixture({configured:false})),{code:"failed-precondition"});
  await assert.rejects(f.request({...input,mode:"save"}),{code:"invalid-argument"});
});
test("price or assignment changes invalidate the preview without creating records",async()=>{
  const f=fixture(),q=await preview(f);
  await assert.rejects(save(f,q,{discountBps:0}),{code:"failed-precondition"});
  f.docs.set("subscriptionConfiguration/commercialPricing",{...pricing,halfYearlySurchargeBps:1000});
  await assert.rejects(save(f,q),{code:"failed-precondition"});
  assert.equal(f.docs.has("subscriptions/GREEN-WAVE"),false);
});

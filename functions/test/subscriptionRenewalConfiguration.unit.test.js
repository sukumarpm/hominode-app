"use strict";
const test=require("node:test");
const assert=require("node:assert/strict");
const {Timestamp}=require("firebase-admin/firestore");
const {buildCommercialRecord,addIndiaMonths}=require("../src/subscription_commercial_record");
const {configureCommercialSubscriptionRenewalCore:configure,runAutomaticCommercialRenewalsCore:automatic}=require("../src/subscription_renewal_configuration");
const start=Date.parse("2027-01-01T00:00:00+05:30"),end=addIndiaMonths(start,12),day=86400000;
const auth={uid:"admin",token:{phone_number:"+919876543210",firebase:{sign_in_provider:"phone"}}};
const pricing={annualPricesMinor:{essential:718800,premium:1078800},halfYearlySurchargeBps:1000};
const path="subscriptions/GREEN-WAVE",pricePath="subscriptionConfiguration/commercialPricing";
function fixture({paid=true,role="superAdmin",status="active",active=true}={}){
  const contract=buildCommercialRecord({planId:"premium",startsAtMs:start,paymentSchedule:"yearly",capacityOverrides:{maxUnits:500}},pricing);
  if(paid)contract.obligations.forEach(o=>o.verifiedPaidMinor=o.amountMinor);
  const original={...contract,communityId:"GREEN-WAVE",status,startsAt:Timestamp.fromMillis(start),endsAt:Timestamp.fromMillis(end),createdAt:Timestamp.fromMillis(start),createdBy:"admin"};
  const docs=new Map([[path,original],[pricePath,pricing],["admins/admin",{uid:"admin",phoneNumber:auth.token.phone_number,role,isActive:active}],["subscriptionPayments/old",{amountMinor:100000}]]);
  let seq=0;
  const collection=name=>({
    doc(id){const path=name+"/"+(id??"event-"+(++seq));return {path,collection:child=>collection(path+"/"+child)};},
    where(field,op,value){assert.equal(name,"subscriptions");assert.equal(field,"renewalSettings.mode");assert.equal(op,"==");
      const query={limit(n){return {async get(){return {docs:[...docs].filter(([key,v])=>/^subscriptions\/[^/]+$/.test(key)&&v.renewalSettings?.mode===value).slice(0,n).map(([key,v])=>({id:key.split("/")[1],data:()=>v}))};}};},startAfter(){throw Error("Unexpected pagination in one-community fixture");}};
      return query;}
  });
  const db={collection,async runTransaction(fn){
    const writes=[];
    const result=await fn({
      async get(ref){assert.equal(writes.length,0,"reads must precede writes");return {exists:docs.has(ref.path),data:()=>docs.get(ref.path)};},
      create(ref,data){writes.push(()=>{assert.equal(docs.has(ref.path),false);docs.set(ref.path,data);});},
      update(ref,data){writes.push(()=>docs.set(ref.path,{...docs.get(ref.path),...data}));},
      set(ref,data){writes.push(()=>docs.set(ref.path,data));},
      delete(ref){writes.push(()=>docs.delete(ref.path));}
    });
    writes.forEach(w=>w());return result;
  }};
  return {db,docs,original,sub:()=>docs.get(path),history:()=>docs.get(path+"/contracts/"+start),
    events:()=>[...docs].filter(([key])=>key.startsWith("subscriptionEvents/")).map(([,v])=>v)};
}
const run=(f,action,changes={},time=end-day,identity=auth)=>configure({db:f.db,auth:identity,data:{communityId:"GREEN-WAVE",contractStartsAtMs:start,action,...changes},now:()=>time});
const terms={mode:"manual",discountBps:1000,paymentSchedule:"half-yearly"};
const tick=(f,time=end)=>automatic({db:f.db,now:()=>time});
test("manual settings editable with outstanding balance; preview has no writes and current financial fields remain fixed",async()=>{
  const f=fixture({paid:false});
  const q=await run(f,"preview",terms);
  assert.equal(q.contract.startsAtMs,end);assert.equal(q.contract.endsAtMs,addIndiaMonths(end,12));
  assert.equal(q.contract.price.totalMinor,1068012);
  assert.equal(q.contract.obligations[1].originalDueAtMs,addIndiaMonths(end,6));
  assert.equal(f.events().length,0);assert.deepEqual(f.sub(),f.original);
  await run(f,"save",terms);
  await run(f,"save",{...terms,discountBps:2000,paymentSchedule:"yearly"});
  const saved=await run(f,"get");
  assert.equal(saved.settings.discountBps,2000);assert.equal(saved.contract.price.totalMinor,863040);
  assert.equal(saved.outstandingMinor,1078800);
  assert.deepEqual(f.sub().price,f.original.price);assert.deepEqual(f.sub().obligations,f.original.obligations);
  assert.equal(f.sub().endsAtMs,end);assert.equal(f.history(),undefined);
  await assert.rejects(run(f,"activate",{quoteToken:saved.quoteToken},end),{code:"failed-precondition"});
});
test("manual activation uses latest central pricing and rejects stale quotes",async()=>{
  const f=fixture();
  const old=await run(f,"save",terms);
  await assert.rejects(run(f,"activate",{quoteToken:old.quoteToken}),{code:"failed-precondition"});
  f.docs.set(pricePath,{annualPricesMinor:{essential:900000,premium:1500000},halfYearlySurchargeBps:2000});
  const fresh=await run(f,"get",{},end);
  assert.equal(fresh.contract.price.totalMinor,1620000);
  assert.deepEqual(f.sub().price,f.original.price);
  await assert.rejects(run(f,"activate",{quoteToken:old.quoteToken},end),{code:"failed-precondition"});
  const result=await run(f,"activate",{quoteToken:fresh.quoteToken},end);
  assert.equal(result.state,"activated");assert.deepEqual(f.history().price,f.original.price);
  assert.equal(f.sub().startsAtMs,end);assert.equal(f.sub().endsAtMs,addIndiaMonths(end,12));
  assert.equal(f.sub().price.totalMinor,1620000);assert.equal(f.sub().obligations[0].verifiedPaidMinor,0);
  assert.equal(f.docs.get("subscriptionPayments/old").amountMinor,100000);
  await assert.rejects(run(f,"activate",{quoteToken:fresh.quoteToken},end),{code:"failed-precondition"});
});
test("automatic renewal activates at expiry, uses current pricing, carries settings and cannot duplicate",async()=>{
  const f=fixture();
  await run(f,"save",{...terms,mode:"automatic"});
  assert.deepEqual(await tick(f,end-1),{activated:0,failed:0});
  f.docs.set(pricePath,{annualPricesMinor:{essential:900000,premium:1500000},halfYearlySurchargeBps:2000});
  assert.deepEqual(await tick(f),{activated:1,failed:0});
  assert.equal(f.sub().price.totalMinor,1620000);
  assert.equal(f.sub().renewalSettings.mode,"automatic");
  assert.equal(f.sub().renewalSettings.contractStartsAtMs,end);
  assert.equal(f.history().startsAtMs,start);
  assert.deepEqual(await tick(f,end+day),{activated:0,failed:0});
  assert.equal(f.events().filter(e=>e.type==="commercial_renewal_activated").length,1);
});
test("automatic renewal is blocked by outstanding payments; switching to manual disables it",async()=>{
  const f=fixture({paid:false});
  await run(f,"save",{...terms,mode:"automatic"});
  assert.deepEqual(await tick(f),{activated:0,failed:0});
  assert.equal(f.history(),undefined);assert.deepEqual(f.sub().price,f.original.price);
  await run(f,"save",terms,end);
  assert.equal(f.sub().renewalSettings.mode,"manual");
  assert.deepEqual(await tick(f,end+day),{activated:0,failed:0});
});
test("only active Super Admin can configure; invalid terms and client prices rejected",async()=>{
  for(const config of [{role:"admin"},{active:false}]){
    const f=fixture(config);
    await assert.rejects(run(f,"save",terms),{code:"permission-denied"});assert.equal(f.events().length,0);
  }
  const f=fixture();
  for(const change of [{discountBps:-1},{mode:"invalid"},{paymentSchedule:"monthly"},{annualPriceMinor:1}]){
    await assert.rejects(run(f,"save",{...terms,...change}),{code:"invalid-argument"});
  }
  await assert.rejects(run(f,"save",terms,end-day,null),{code:"unauthenticated"});
  assert.equal(f.events().length,0);
});
test("automatic renewal is opt-in and suspended community cannot activate",async()=>{
  const f=fixture();
  assert.deepEqual(await tick(f),{activated:0,failed:0});
  await run(f,"save",{...terms,mode:"automatic"});
  f.docs.set(path,{...f.sub(),status:"suspended"});
  assert.deepEqual(await tick(f),{activated:0,failed:0});
  assert.equal(f.history(),undefined);
});

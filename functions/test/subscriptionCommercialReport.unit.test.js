"use strict";
const test=require("node:test");
const assert=require("node:assert/strict");
const {buildCommercialRecord}=require("../src/subscription_commercial_record");
const {getCommercialSubscriptionReportCore:getReport,buildSubscriptionReportRow:row}=require("../src/subscription_commercial_report");
const start=Date.parse("2026-12-13T00:00:00+05:30");
const now=Date.parse("2026-12-17T12:00:00+05:30");
const extended=Date.parse("2027-01-15T23:59:59.999+05:30");
const pricing={annualPricesMinor:{essential:718800,premium:1078800},halfYearlySurchargeBps:500};
const auth={uid:"admin",token:{phone_number:"+919876543210",firebase:{sign_in_provider:"phone"}}};
function contract(id,planId="premium",paymentSchedule="yearly"){
  return {...buildCommercialRecord({planId,startsAtMs:start,paymentSchedule},pricing),communityId:id,status:"active"};
}
test("annual balances honor verified payments and extended deadline",()=>{
  const r=contract("GREEN-WAVE");
  r.obligations[0].verifiedPaidMinor=100000;r.obligations[0].extendedDueAtMs=extended;
  const result=row("GREEN-WAVE",{name:"Green Wave Residences"},r,now);
  assert.equal(result.totalMinor,1078800);assert.equal(result.verifiedPaidMinor,100000);
  assert.equal(result.outstandingMinor,978800);assert.equal(result.overdueMinor,0);
  assert.equal(result.obligations[0].dueAtMs,extended);assert.equal(result.obligations[0].originalDueAtMs,start);
  assert.equal(result.obligations[0].paymentStatus,"extension_granted");
  assert.equal(row("GREEN-WAVE",{},r,extended).overdueMinor,978800);
});
test("half-yearly obligations counted independently; renewal mode is contract-specific",()=>{
  const r=contract("HALF","premium","half-yearly");
  r.renewalSettings={mode:"automatic",contractStartsAtMs:start};
  const result=row("HALF",{},r,now);
  assert.equal(result.totalMinor,1132740);assert.equal(result.outstandingMinor,1132740);
  assert.equal(result.obligations.length,2);assert.equal(result.overdueMinor,566370);
  assert.equal(result.obligations[0].overdue,true);assert.equal(result.obligations[1].overdue,false);
  assert.equal(result.renewalMode,"automatic");
  r.renewalSettings.contractStartsAtMs=start-1;
  assert.equal(row("HALF",{},r,now).renewalMode,"manual");
});
test("promotional, legacy, unassigned and invalid records remain distinguishable",()=>{
  const free=row("FREE",{},contract("FREE","promotional","none"),now);
  assert.equal(free.totalMinor,0);assert.equal(free.renewalMode,null);assert.deepEqual(free.obligations,[]);
  assert.equal(row("OLD",{},{schemaVersion:1,planId:"plus"},now).recordType,"legacy");
  assert.equal(row("OLD",{},{schemaVersion:1,planId:"plus"},now).outstandingMinor,null);
  assert.equal(row("EMPTY",{},null,now).recordType,"unassigned");
  const bad=contract("BAD");bad.price.totalMinor=1;
  assert.equal(row("BAD",{},bad,now).recordType,"invalid");
  assert.equal(row("BAD",{},bad,now).totalMinor,null);
});
function fixture({role="superAdmin",active=true}={}){
  const reads=[];
  const docs=(entries)=>entries.map(([id,v])=>({id,data:()=>v}));
  const db={collection(name){
    if(name==="admins")return {doc(){return {async get(){return {exists:true,data:()=>({uid:"admin",phoneNumber:auth.token.phone_number,role,isActive:active})};}};}};
    reads.push(name);
    if(name==="communities")return {select(field){assert.equal(field,"name");return {async get(){return {docs:docs([["GREEN-WAVE",{name:"Green Wave"}],["EMPTY",{name:"Empty"}]])};}};}};
    if(name==="subscriptions")return {async get(){return {docs:docs([["GREEN-WAVE",contract("GREEN-WAVE")],["ORPHAN",contract("ORPHAN")]])};}};
    throw Error("Unexpected collection "+name);
  }};
  return {db,reads};
}
test("report includes all communities and orphan records, without exposing raw records",async()=>{
  const f=fixture();const result=await getReport({db:f.db,auth,data:{},now:()=>now});
  assert.equal(result.asOfMs,now);assert.equal(result.rows.length,3);
  assert.deepEqual(result.rows.map(r=>r.communityId),["EMPTY","GREEN-WAVE","ORPHAN"]);
  assert.equal(result.rows[0].recordType,"unassigned");assert.equal(result.rows[1].communityName,"Green Wave");
  assert.equal(result.rows[1].capacityOverrides,undefined);
});
test("non-Super Admin, inactive, unauthenticated and invalid requests cannot read platform data",async()=>{
  for(const options of [{role:"admin"},{active:false}]){
    const f=fixture(options);
    await assert.rejects(getReport({db:f.db,auth,data:{}}),{code:"permission-denied"});
    assert.deepEqual(f.reads,[]);
  }
  const f=fixture();
  await assert.rejects(getReport({db:f.db,auth:null,data:{}}),{code:"unauthenticated"});
  await assert.rejects(getReport({db:f.db,auth,data:{communityId:"GREEN-WAVE"}}),{code:"invalid-argument"});
  assert.deepEqual(f.reads,[]);
});

test("scheduled Promotional conversion exposes only initial payable obligation separately from current free contract",async()=>{
  const f=fixture();
  const original=f.db.collection;
  const effective=Date.parse("2027-03-17T00:00:00+05:30");
  const free=contract("FREE","promotional","none");
  free.conversion={state:"scheduled",effectiveAtMs:effective,contract:buildCommercialRecord({
    planId:"premium",startsAtMs:effective,paymentSchedule:"half-yearly"
  },pricing)};
  f.db.collection=name=>name==="subscriptions"?{async get(){return {docs:[{id:"FREE",data:()=>free}]};}}:original(name);
  const result=await getReport({db:f.db,auth,data:{},now:()=>now});
  const current=result.rows.find(r=>r.communityId==="FREE");
  assert.equal(current.planId,"promotional");
  assert.equal(current.totalMinor,0);
  assert.equal(current.conversionPlanId,"premium");
  assert.equal(result.conversionDues.length,1);
  assert.equal(result.conversionDues[0].status,"conversion_scheduled");
  assert.equal(result.conversionDues[0].obligations.length,1);
  assert.equal(result.conversionDues[0].obligations[0].dueAtMs,effective);
});

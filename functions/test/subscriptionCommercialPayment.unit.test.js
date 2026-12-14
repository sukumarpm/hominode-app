"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const {buildCommercialRecord, addIndiaMonths} = require("../src/subscription_commercial_record");
const {recordCommercialSubscriptionPaymentCore: record} = require("../src/subscription_commercial_payment");

const start = Date.parse("2027-01-01T00:00:00+05:30");
const now = () => addIndiaMonths(start, 7);
const auth = {uid:"admin", token:{phone_number:"+919876543210", firebase:{sign_in_provider:"phone"}}};
const pricing = {annualPricesMinor:{essential:718800,premium:1078800},halfYearlySurchargeBps:1000};
const input = {communityId:"GREEN-WAVE",contractStartsAtMs:start,installment:1,
  amountMinor:300000,paidAtMs:now(),method:"upi",reference:"QA-REF-001"};
function fixture({role="superAdmin",active=true,phone=auth.token.phone_number,planId="premium",discountBps=0,schedule="yearly",schemaVersion=2}={}) {
  const docs = new Map([
    ["admins/admin",{uid:"admin",phoneNumber:phone,role,isActive:active}],
    ["subscriptions/GREEN-WAVE",{...buildCommercialRecord({planId,startsAtMs:start,
      discountBps,paymentSchedule:planId==="promotional"?"none":schedule},pricing),
      communityId:"GREEN-WAVE",status:"active",schemaVersion}],
  ]);
  let sequence=0;
  const db={collection(name){return {doc(id){return {path:name+"/"+(id??"event-"+(++sequence))};}};},
    async runTransaction(fn){
      const writes=[];
      const result=await fn({
        async get(ref){assert.equal(writes.length,0,"reads must precede writes");return {exists:docs.has(ref.path),data:()=>docs.get(ref.path)};},
        create(ref,data){writes.push(()=>{assert.equal(docs.has(ref.path),false);docs.set(ref.path,data);});},
        update(ref,data){writes.push(()=>{assert.equal(docs.has(ref.path),true);docs.set(ref.path,{...docs.get(ref.path),...data});});},
      });
      for(const write of writes)write();
      return result;
    }};
  return {db,docs,sub:()=>docs.get("subscriptions/GREEN-WAVE"),
    payments:()=>[...docs].filter(([key])=>key.startsWith("subscriptionPayments/")).map(([,value])=>value),
    events:()=>[...docs].filter(([key])=>key.startsWith("subscriptionEvents/")).map(([,value])=>value)};
}
const pay=(f,changes={},identity=auth)=>record({db:f.db,auth:identity,data:{...input,...changes},now});
test("partial and final verified payments update balance, restrictions and audit",async()=>{
  const f=fixture();
  const first=await pay(f);
  assert.equal(first.outstandingMinor,778800);
  assert.equal(first.restrictNewBills,true);
  assert.equal(first.restrictNewPaidFacilityBookings,true);
  assert.equal(f.sub().obligations[0].verifiedPaidMinor,300000);
  assert.equal(f.payments()[0].verifiedBy,"admin");
  assert.equal(f.events()[0].type,"commercial_payment_verified");
  const last=await pay(f,{amountMinor:778800,reference:"QA-REF-002"});
  assert.equal(last.outstandingMinor,0);
  assert.equal(last.paymentStatus,"paid");
  assert.equal(last.restrictNewBills,false);
  assert.equal(last.restrictNewPaidFacilityBookings,false);
  assert.equal(f.sub().obligations[0].verifiedPaidMinor,1078800);
  assert.equal(f.payments().length,2);
  assert.equal(f.events().length,2);
});
test("identical reference retry is idempotent; conflicting reuse is rejected",async()=>{
  const f=fixture();
  const first=await pay(f);
  const retry=await pay(f,{reference:" qa-ref-001 "});
  assert.deepEqual(retry,{...first,duplicate:true});
  await assert.rejects(pay(f,{amountMinor:1}),{code:"already-exists"});
  await assert.rejects(pay(f,{communityId:"BLUE-VALLEY"}),{code:"already-exists"});
  assert.equal(f.payments().length,1);
  assert.equal(f.events().length,1);
  assert.equal(f.sub().obligations[0].verifiedPaidMinor,300000);
});
test("overpayment, nonexistent installment and stale contract do not write",async()=>{
  const f=fixture();
  for(const changes of [{amountMinor:1078801},{installment:2},{contractStartsAtMs:start-1}]){
    await assert.rejects(pay(f,changes),{code:"failed-precondition"});
  }
  assert.equal(f.payments().length,0);
  assert.equal(f.events().length,0);
  assert.equal(f.sub().obligations[0].verifiedPaidMinor,0);
});
test("another overdue installment retains restrictions after first is cleared",async()=>{
  const f=fixture({schedule:"half-yearly"});
  const amount=f.sub().obligations[0].amountMinor;
  const first=await pay(f,{amountMinor:amount});
  assert.equal(first.paymentStatus,"paid");
  assert.equal(first.restrictNewBills,true);
  const second=await pay(f,{installment:2,amountMinor:f.sub().obligations[1].amountMinor,reference:"QA-REF-002"});
  assert.equal(second.restrictNewBills,false);
  assert.equal(second.restrictNewPaidFacilityBookings,false);
});
test("only active matching Super Admin phone identity may record payments",async()=>{
  for(const config of [{role:"admin"},{active:false},{phone:"+919999999999"}]){
    const f=fixture(config);
    await assert.rejects(pay(f),{code:"permission-denied"});
    assert.equal(f.payments().length,0);
  }
  await assert.rejects(pay(fixture(),{},null),{code:"unauthenticated"});
});
test("rejects invalid fields, amounts, dates, methods and references",async()=>{
  const f=fixture();
  for(const changes of [{amountMinor:0},{amountMinor:-1},{amountMinor:1.5},{paidAtMs:now()+1},
    {method:"unknown"},{reference:""},{currency:"USD"},{installment:3}]){
    await assert.rejects(pay(f,changes),{code:"invalid-argument"});
  }
  assert.equal(f.payments().length,0);
});
test("legacy, promotional and fully discounted subscriptions cannot accept payment",async()=>{
  for(const config of [{schemaVersion:1},{planId:"promotional"},{discountBps:10000}]){
    const f=fixture(config);
    await assert.rejects(pay(f),{code:"failed-precondition"});
    assert.equal(f.payments().length,0);
    assert.equal(f.events().length,0);
  }
});

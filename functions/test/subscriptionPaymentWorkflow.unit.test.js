"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const storage = require("firebase-admin/storage");
const {buildCommercialRecord} = require("../src/subscription_commercial_record");
const {getSubscriptionPaymentConfigCore, updateSubscriptionPaymentConfigCore} = require("../src/subscription_payment_config");
const {submitCommercialSubscriptionPaymentCore} = require("../src/subscription_commercial_submission");
const {getAdminCommercialSubscriptionPaymentContextCore} = require("../src/subscription_commercial_admin_context");
const {extendCommercialSubscriptionDeadlineCore, runCommercialSubscriptionRemindersCore} = require("../src/subscription_commercial_reminders");

const communityId = "GREEN-WAVE";
const start = Date.parse("2027-01-01T00:00:00+05:30");
const day = 86400000;
const now = () => start + 4 * day;
const phone = "+919876543210";
const auth = uid => ({uid, token:{phone_number:phone, firebase:{sign_in_provider:"phone"}}});
const config = {upi:{enabled:true,vpa:"hominode@bank",payeeName:"Hominode"},
  bank:{enabled:false}};
const input = {communityId,contractStartsAtMs:start,installment:1,amountMinor:1078800,
  paidAtMs:start,method:"upi",reference:"QA-REF-001"};

function fixture() {
  const docs = new Map();
  for (const [uid,role,scope] of [["sa","superAdmin",[]],["admin","admin",[communityId]],["other","admin",["BLUE-VALLEY"]]]) {
    docs.set("admins/"+uid,{uid,role,phoneNumber:phone,isActive:true,authorizedCommunityIds:scope});
  }
  docs.set("subscriptions/"+communityId,{...buildCommercialRecord({planId:"premium",startsAtMs:start,
    paymentSchedule:"yearly"},{annualPricesMinor:{premium:1078800}}),communityId,status:"active"});
  docs.set("communities/"+communityId,{name:"Green Wave"});
  let seq=0;
  function ref(path) {
    return {path,id:path.split("/").pop(),async get(){return snap(this);},
      async create(value){assert.ok(!docs.has(path));docs.set(path,value);},
      async update(value){assert.ok(docs.has(path));docs.set(path,{...docs.get(path),...value});}};
  }
  function snap(r) {return {ref:r,id:r.id,exists:docs.has(r.path),data:()=>docs.get(r.path)};}
  function query(name,filters=[],max=Infinity,after=null) {
    return {doc(id){return ref(name+"/"+(id??"auto-"+(++seq)));},
      where(key,op,value){return query(name,[...filters,[key,op,value]],max,after);},
      orderBy(){return this;},limit(n){return query(name,filters,n,after);},
      startAfter(cursor){return query(name,filters,max,cursor.id);},
      async get(){
        const rows=[...docs.keys()].filter(p=>p.startsWith(name+"/")).sort().map(p=>snap(ref(p)))
          .filter(d=>(after===null||d.id>after)&&filters.every(([k,op,v])=>
            op==="=="?d.data()[k]===v:op==="array-contains"&&Array.isArray(d.data()[k])&&d.data()[k].includes(v))).slice(0,max);
        return {docs:rows,size:rows.length,empty:rows.length===0};
      }};
  }
  const db={collection:query,async runTransaction(fn){
    const writes=[];
    const result=await fn({
      async get(r){assert.equal(writes.length,0,"reads must precede writes");return snap(r);},
      create(r,v){writes.push(()=>r.create(v));},
      set(r,v){writes.push(()=>docs.set(r.path,v));},
      update(r,v){writes.push(()=>r.update(v));}
    });
    for(const write of writes)await write();
    return result;
  }};
  return {db,docs,record:()=>docs.get("subscriptions/"+communityId),
    events:()=>[...docs].filter(([p])=>p.startsWith("subscriptionEvents/")).map(([,v])=>v)};
}
const configure = (f,uid="sa",value=config)=>updateSubscriptionPaymentConfigCore({db:f.db,auth:auth(uid),data:{config:value}});
const submit = (f,uid="admin",changes={})=>submitCommercialSubscriptionPaymentCore({db:f.db,auth:auth(uid),data:{...input,...changes},now});
const context = (f,uid="admin")=>getAdminCommercialSubscriptionPaymentContextCore({db:f.db,auth:auth(uid),data:{communityId}});
const extend = (f,uid="sa",changes={})=>extendCommercialSubscriptionDeadlineCore({db:f.db,auth:auth(uid),now,
  data:{communityId,contractStartsAtMs:start,installment:1,extendedDueAtMs:start+30*day,...changes}});

test("only Super Admin configures payment methods; scoped Admin reads enabled details",async()=>{
  const f=fixture();
  await assert.rejects(configure(f,"admin"),{code:"permission-denied"});
  assert.equal(f.events().length,0);
  await configure(f);
  const read=uid=>getSubscriptionPaymentConfigCore({db:f.db,auth:auth(uid),data:{communityId}});
  assert.equal((await read("admin")).upi.vpa,config.upi.vpa);
  assert.deepEqual((await read("admin")).bank,{enabled:false});
  await assert.rejects(read("other"),{code:"permission-denied"});
  assert.equal(f.events()[0].type,"subscription_payment_methods_updated");
  await configure(f,"sa",{...config,upi:{...config.upi,enabled:false}});
  assert.deepEqual((await read("admin")).upi,{enabled:false});
  assert.equal((await read("sa")).upi.vpa,config.upi.vpa);
  assert.equal((await read("sa")).upi.enabled,false);
  await assert.rejects(submit(f),{code:"failed-precondition"});
});

test("Community Admin context shows frozen contract pricing and exact outstanding balance",async()=>{
  const f=fixture();
  const record={...buildCommercialRecord({planId:"premium",startsAtMs:start,discountBps:1000,
    paymentSchedule:"half-yearly"},{annualPricesMinor:{premium:1078800},halfYearlySurchargeBps:1000}),
    communityId,status:"active"};
  record.obligations[0].verifiedPaidMinor=100000;
  f.docs.set("subscriptions/"+communityId,record);
  await configure(f);
  const view=await context(f);
  assert.equal(view.status,"active");
  assert.equal(view.planId,"premium");
  assert.equal(view.contractStartsAtMs,start);
  assert.equal(view.contractEndsAtMs,record.endsAtMs);
  assert.equal(view.paymentSchedule,"half-yearly");
  assert.deepEqual(view.price,{
    annualPriceMinor:1078800,discountBps:1000,discountMinor:107880,
    surchargeBps:1000,surchargeMinor:97092,
  });
  assert.equal(view.totalAmountMinor,1068012);
  assert.equal(view.obligations[0].verifiedPaidMinor,100000);
  assert.equal(view.obligations[0].outstandingMinor,434006);
  assert.equal(view.obligations[1].outstandingMinor,534006);
  await assert.rejects(context(f,"other"),{code:"permission-denied"});
});

test("Community Admin history includes prior contract years and only its own community",async()=>{
  const f=fixture();
  await configure(f);
  const past=start-365*day;
  f.docs.set("subscriptionPaymentSubmissions/prior",{...input,contractStartsAtMs:past,
    paidAtMs:start,submittedBy:"previous-admin",status:"rejected",reviewReason:"No matching payment"});
  f.docs.set("subscriptionPaymentSubmissions/other",{...input,communityId:"BLUE-VALLEY",
    contractStartsAtMs:past,submittedBy:"other",status:"rejected",reviewReason:"Private other community"});
  const view=await context(f);
  assert.equal(view.submissions.length,1);
  assert.equal(view.submissions[0].submissionId,"prior");
  assert.equal(view.submissions[0].contractStartsAtMs,past);
  assert.equal(view.submissions[0].paidAtMs,start);
  assert.equal(view.submissions[0].reviewReason,"No matching payment");
  assert.equal(view.obligations[0].outstandingMinor,1078800);
});

test("submission is scoped, validates method and proof ownership, and leaves balance unchanged",async()=>{
  const f=fixture();
  await configure(f);
  await assert.rejects(submit(f,"other"),{code:"permission-denied"});
  await assert.rejects(submit(f,"sa"),{code:"permission-denied"});
  await assert.rejects(submit(f,"admin",{method:"bank_transfer"}),{code:"failed-precondition"});
  await assert.rejects(submit(f,"admin",{proofStoragePath:"subscription-payment-proofs/GREEN-WAVE/other/proof.pdf"}),{code:"invalid-argument"});
  await assert.rejects(submit(f,"admin",{amountMinor:1078801}),{code:"failed-precondition"});
  await assert.rejects(submit(f,"admin",{amountMinor:1078799}),{code:"failed-precondition"});
  const first=await submit(f);
  assert.equal(first.status,"pending");
  assert.equal(first.duplicate,false);
  assert.deepEqual(await submit(f),{...first,duplicate:true});
  assert.equal(f.record().obligations[0].verifiedPaidMinor,0);
  assert.equal(f.events().filter(e=>e.type==="commercial_payment_submitted").length,1);
  const view=await context(f);
  assert.equal(view.paymentSchedule,"yearly");
  await assert.rejects(submit(f,"admin",{paymentSchedule:"half-yearly"}),{code:"invalid-argument"});
  await assert.rejects(submit(f,"admin",{installment:2}),{code:"failed-precondition"});
  assert.equal(view.submissions[0].submissionId,first.submissionId);
  assert.equal(view.submissions[0].contractStartsAtMs,start);
  assert.equal(view.obligations[0].outstandingMinor,1078800);
  await assert.rejects(context(f,"other"),{code:"permission-denied"});
});

test("Super Admin review is idempotent, rejection preserves balance, approval creates one private PDF",async(t)=>{
  const files=new Map();
  // Mock the storage module before loading the approval module's destructured dependency.
  t.mock.method(storage,"getStorage",()=>({bucket:()=>({file:p=>({
    exists:async()=>[files.has(p)],
    save:async(bytes,options)=>{assert.equal(options.contentType,"application/pdf");files.set(p,bytes);},
    download:async()=>[files.get(p)]
  })})}));
  const approvalPath=require.resolve("../src/subscription_commercial_approval");
  delete require.cache[approvalPath];
  t.after(()=>{delete require.cache[approvalPath];});
  const {reviewCommercialSubscriptionPaymentCore:review,getCommercialSubscriptionReceiptCore:receipt}=require(approvalPath);
  const f=fixture();
  await configure(f);
  const first=await submit(f);
  const decide=(id,decision,uid="sa",reason)=>review({db:f.db,auth:auth(uid),data:{submissionId:id,decision,...(reason===undefined?{}:{reason})},now});
  await assert.rejects(decide(first.submissionId,"approve","admin"),{code:"permission-denied"});
  const submissionPath="subscriptionPaymentSubmissions/"+first.submissionId;
  const rejectionEvents=()=>f.events().filter(e=>e.type==="commercial_payment_rejected");
  for(const invalid of [undefined,null,123,"","   ","x".repeat(501)]) {
    await assert.rejects(decide(first.submissionId,"reject","sa",invalid),{code:"invalid-argument"});
    assert.equal(f.docs.get(submissionPath).status,"pending");
    assert.equal(rejectionEvents().length,0);
    assert.equal(f.record().obligations[0].verifiedPaidMinor,0);
  }
  const reason="No bank transfer received.";
  await assert.rejects(decide(first.submissionId,"reject","admin",reason),{code:"permission-denied"});
  assert.equal((await decide(first.submissionId,"reject","sa","  "+reason+"  ")).status,"rejected");
  assert.equal(f.docs.get(submissionPath).reviewReason,reason);
  assert.equal(rejectionEvents().length,1);
  assert.equal(rejectionEvents()[0].reason,reason);
  assert.equal((await decide(first.submissionId,"reject","sa",reason)).duplicate,true);
  assert.equal(rejectionEvents().length,1);
  assert.equal(files.size,0);
  await assert.rejects(decide(first.submissionId,"approve"),{code:"failed-precondition"});
  assert.equal(f.record().obligations[0].verifiedPaidMinor,0);
  // Rejected reports are history, not successful money movement. A scoped
  // Community Admin must receive the reason and original contract year.
  const rejectedView=await context(f);
  assert.equal(rejectedView.obligations[0].outstandingMinor,1078800);
  const rejected=rejectedView.submissions.find(item=>item.submissionId===first.submissionId);
  assert.equal(rejected.status,"rejected");
  assert.equal(rejected.reviewReason,reason);
  assert.equal(rejected.contractStartsAtMs,start);
  assert.equal(rejected.reference,input.reference);
  assert.equal(rejected.receiptNumber,null);
  await assert.rejects(context(f,"other"),{code:"permission-denied"});
  const second=await submit(f,"admin",{reference:"QA-REF-002"});
  const secondPath="subscriptionPaymentSubmissions/"+second.submissionId;
  // A pending partial report from an older client must not be approved.
  f.docs.get(secondPath).amountMinor=300000;
  await assert.rejects(decide(second.submissionId,"approve"),{code:"failed-precondition"});
  assert.equal(f.docs.get(secondPath).status,"pending");
  assert.equal(f.record().obligations[0].verifiedPaidMinor,0);
  assert.equal(files.size,0);
  f.docs.get(secondPath).amountMinor=1078800;
  const result=await decide(second.submissionId,"approve");
  assert.equal(result.status,"approved");
  assert.equal(result.receipt.paymentSchedule,"yearly");
  assert.equal(result.receipt.remainingMinor,0);
  assert.equal(f.record().obligations[0].verifiedPaidMinor,1078800);
  const approvedView=await context(f);
  assert.equal(approvedView.obligations[0].outstandingMinor,0);
  assert.equal(approvedView.submissions.find(item=>item.submissionId===first.submissionId).status,"rejected");
  const approved=approvedView.submissions.find(item=>item.submissionId===second.submissionId);
  assert.equal(approved.status,"approved");
  assert.equal(approved.reviewReason,null);
  assert.equal(approved.receiptNumber,result.receipt.receiptNumber);
  assert.equal((await decide(second.submissionId,"approve")).duplicate,true);
  assert.equal(f.record().obligations[0].verifiedPaidMinor,1078800);
  assert.equal(files.size,1);
  assert.equal(result.receipt.storagePath,"private_subscription_receipts/GREEN-WAVE/HOM-00000001.pdf");
  const pdf=files.get(result.receipt.storagePath).toString("ascii");
  assert.ok(pdf.startsWith("%PDF-1.4"));
  assert.ok(pdf.includes("HOM-00000001"));
  for (const marker of ["/Subtype /Image", "/Logo Do", "Green Wave", "Hominode Premium", "01 Jan 2027", "AMOUNT RECEIVED", "INR 10,788.00", "INR 0.00", "QA-REF-002", "CONTRACT PAYMENT SUMMARY"]) {
    assert.ok(pdf.includes(marker), "Receipt must contain " + marker);
  }
  const read=uid=>receipt({db:f.db,auth:auth(uid),data:{submissionId:second.submissionId}});
  assert.equal(Buffer.from((await read("admin")).contentBase64,"base64").toString("ascii"),pdf);
  // A later change to community details must not change the original receipt snapshot.
  f.docs.get("communities/"+communityId).name="Renamed community";
  assert.equal(Buffer.from((await read("admin")).contentBase64,"base64").toString("ascii"),pdf);
  // Old stored receipt files remain untouched; authorized downloads use the saved snapshot.
  const oldPdf=Buffer.from("%PDF-1.4 old layout");
  files.set(result.receipt.storagePath,oldPdf);
  assert.equal(Buffer.from((await read("sa")).contentBase64,"base64").toString("ascii"),pdf);
  assert.deepEqual(files.get(result.receipt.storagePath),oldPdf);
  assert.equal(f.record().obligations[0].verifiedPaidMinor,1078800);
  await assert.rejects(read("other"),{code:"permission-denied"});
});

test("half-yearly and existing part-paid obligations require exact scheduled outstanding amount",async()=>{
  const f=fixture();
  await configure(f);
  f.docs.set("subscriptions/"+communityId,{...buildCommercialRecord({planId:"premium",startsAtMs:start,
    paymentSchedule:"half-yearly"},{annualPricesMinor:{premium:1078800},halfYearlySurchargeBps:1000}),communityId,status:"active"});
  assert.equal((await context(f)).paymentSchedule,"half-yearly");
  const [first,second]=f.record().obligations;
  assert.equal(first.amountMinor,593340);
  assert.equal(second.amountMinor,593340);
  await assert.rejects(submit(f,"admin",{amountMinor:100000}),{code:"failed-precondition"});
  await assert.rejects(submit(f,"admin",{amountMinor:1186680}),{code:"failed-precondition"});
  assert.equal((await submit(f,"admin",{amountMinor:first.amountMinor})).status,"pending");
  assert.equal((await submit(f,"admin",{installment:2,amountMinor:second.amountMinor,reference:"QA-HALF-002"})).status,"pending");
  const legacy=fixture();
  await configure(legacy);
  legacy.record().obligations[0].verifiedPaidMinor=100000;
  await assert.rejects(submit(legacy,"admin",{amountMinor:100000}),{code:"failed-precondition"});
  assert.equal((await submit(legacy,"admin",{amountMinor:978800})).status,"pending");
  assert.equal(legacy.record().obligations[0].verifiedPaidMinor,100000);
  // Fail closed if the stored obligations do not match the assigned schedule.
  const corrupt=fixture();
  await configure(corrupt);
  corrupt.record().obligations.push({...corrupt.record().obligations[0],installment:2});
  await assert.rejects(context(corrupt),{code:"failed-precondition"});
  await assert.rejects(submit(corrupt,"admin",{installment:2}),{code:"failed-precondition"});
});

test("deadline extension requires Super Admin, preserves original due date and cannot shorten",async()=>{
  const f=fixture();
  await assert.rejects(extend(f,"admin"),{code:"permission-denied"});
  const first=await extend(f);
  assert.equal(first.duplicate,false);
  assert.equal(f.record().obligations[0].originalDueAtMs,start);
  assert.equal(f.record().obligations[0].extendedDueAtMs,start+30*day);
  assert.equal((await extend(f)).duplicate,true);
  await assert.rejects(extend(f,"sa",{extendedDueAtMs:start+20*day}),{code:"failed-precondition"});
  assert.equal(f.events().length,1);
});

test("scheduled reminders persist skipped stages, do not repeat and skip fully paid obligations",async()=>{
  const f=fixture();
  // No recipients: exercise scheduler persistence without real notification delivery.
  f.docs.delete("admins/admin");
  const run=()=>runCommercialSubscriptionRemindersCore({db:f.db,now});
  assert.deepEqual(await run(),{scanned:1,reminders:1,errors:0});
  assert.deepEqual(f.record().obligations[0].sentReminderStages,[0,1,2]);
  assert.deepEqual(await run(),{scanned:1,reminders:0,errors:0});
  assert.equal(f.events().filter(e=>e.type==="commercial_payment_reminder_sent").length,1);
  const paid=fixture();
  paid.record().obligations[0].verifiedPaidMinor=paid.record().obligations[0].amountMinor;
  assert.deepEqual(await runCommercialSubscriptionRemindersCore({db:paid.db,now}),{scanned:1,reminders:0,errors:0});
});

const test=require('node:test');const assert=require('node:assert/strict');const fs=require('node:fs');const {createHash}=require('node:crypto');
const {initializeApp,deleteApp}=require('firebase-admin/app');const {getFirestore}=require('firebase-admin/firestore');
const {initializeTestEnvironment,assertFails,assertSucceeds}=require('@firebase/rules-unit-testing');
const {fixture,auth}=require('./helpers/facility_payment_fixture');const {recordFacilityRefundCore:record}=require('../src/facility_refund');
const enabled=!!process.env.FIRESTORE_EMULATOR_HOST;let app,db;const run=(name,fn)=>test(name,{skip:!enabled},fn);
test.before(()=>{if(enabled){app=initializeApp({projectId:'demo-hominode-refund-f3'},'facility-refund-f3');db=getFirestore(app);}});
test.after(async()=>{if(app)await deleteApp(app);});
async function setup(){const f=await fixture(db),b=await f.create(),paid=await f.verify(b.bookingId);
 const request={bookingId:b.bookingId,transactionId:paid.transactionId,amountMinor:5000,reason:'Exceptional refund already paid externally',payoutMethod:'bank_transfer',
  payoutAtMs:f.now(),payoutReference:`payout-${b.bookingId}`,fundingSource:'community',communityFundsConfirmed:true,payoutCompleted:true,idempotencyKey:'refund-1'};
 return {...f,b,paid,request,refund:patch=>record({db,auth:auth(f.A),now:f.now,data:{...request,...patch}})};}
run('F3 concurrent identical payouts with different keys create one immutable refund and audit',async()=>{
 const f=await setup();const outcomes=await Promise.all([f.refund({idempotencyKey:'key1'}),f.refund({idempotencyKey:'key2'})]);
 assert.equal(outcomes[0].refundId,outcomes[1].refundId);
 assert.equal((await db.collection('facilityRefundTransactions').where('communityId','==',f.C).get()).size,1);
 assert.ok(await f.read(`auditLogs/${outcomes[0].refundId}`));
});
run('F3 concurrent payouts serialize against original receipt and reject cumulative over-refund',async()=>{
 const f=await setup();const outcomes=await Promise.allSettled([f.refund({amountMinor:15000}),f.refund({amountMinor:15000,idempotencyKey:'second',payoutReference:`other-${f.b.bookingId}`})]);
 assert.equal(outcomes.filter(r=>r.status==='fulfilled').length,1);assert.equal(outcomes.filter(r=>r.status==='rejected').length,1);
 const saved=await f.read(`facilityRefundAccounts/${f.paid.transactionId}`);assert.equal(saved.refundedMinor,15000);
 const bill=await f.read(`bills/${f.paid.billId}`);assert.equal(bill.status,'paid');assert.equal(bill.outstandingAmountMinor,0);assert.equal(bill.paidAmountMinor,25000);
});
run('F3 audit commit failure rolls back refund, payout guard and accumulator',async()=>{
 const f=await setup();const digest=createHash('sha256').update(JSON.stringify([f.C,f.request.idempotencyKey])).digest('hex');
 await db.collection('auditLogs').doc(`facility_refund_${digest}`).set({orphan:true});await assert.rejects(f.refund());
 for(const collection of ['facilityRefundTransactions','facilityRefundPayoutGuards','facilityRefundAccounts']) assert.equal((await db.collection(collection).where('communityId','==',f.C).get()).size,0);
});
for(const rules of ['firestore.rules','deployment/storage-minimal/firestore.rules'])run(`F3 rules ${rules}: scoped reads and immutable backend-only refund writes`,async()=>{
 const [host,port]=process.env.FIRESTORE_EMULATOR_HOST.split(':');
 const env=await initializeTestEnvironment({projectId:'demo-hominode-refund-f3',firestore:{host,port:Number(port),rules:fs.readFileSync(rules,'utf8')}});
 try{const f=await setup(),r=await f.refund();
  const admin=env.authenticatedContext(f.A,auth(f.A).token).firestore(),resident=env.authenticatedContext(f.R,auth(f.R).token).firestore();
  const stranger='other-'+f.R;await f.ref(`users/${stranger}`).set({...await f.read(`users/${f.R}`),uid:stranger});
  const other=env.authenticatedContext(stranger,auth(stranger).token).firestore();
  for(const client of [admin,resident]){const ref=client.collection('facilityRefundTransactions').doc(r.refundId);await assertSucceeds(ref.get());await assertFails(ref.update({amountMinor:1}));await assertFails(ref.delete());
   await assertFails(client.collection('facilityRefundTransactions').doc('forged').set({communityId:f.C,residentId:f.R,amountMinor:1}));
   await assertFails(client.collection('facilityRefundAccounts').doc(f.paid.transactionId).update({refundedMinor:0}));}
  await assertFails(other.collection('facilityRefundTransactions').doc(r.refundId).get());
  await assertFails(env.unauthenticatedContext().firestore().collection('facilityRefundTransactions').doc(r.refundId).get());
 }finally{await env.cleanup();}
});

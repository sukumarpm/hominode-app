const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const {initializeApp,deleteApp} = require('firebase-admin/app');
const {getFirestore} = require('firebase-admin/firestore');
const {initializeTestEnvironment,assertFails,assertSucceeds} = require('@firebase/rules-unit-testing');
const {fixture,auth} = require('./helpers/facility_payment_fixture');
const {additionalBillId} = require('../src/billing_additional');
const enabled=!!process.env.FIRESTORE_EMULATOR_HOST;
const run=(name,fn)=>test(name,{skip:!enabled},fn);
let app,db;
test.before(()=>{if(enabled){app=initializeApp({projectId:'demo-hominode-facility-f1'},'facility-f1');db=getFirestore(app);}});
test.after(async()=>{if(app)await deleteApp(app);});
run('F1 real transactions: concurrent verifications persist one charge and allocation',async()=>{
  const f=await fixture(db),b=await f.create();
  const results=await Promise.all(['one','two'].map(idempotencyKey=>f.verify(b.bookingId,{idempotencyKey,paymentMethod:'upi',paymentReference:`bank-${b.bookingId}`})));
  assert.equal(results[0].transactionId,results[1].transactionId);
  const payments=await db.collection('paymentTransactions').where('communityId','==',f.C).get();
  assert.equal(payments.size,1);
  const allocations=await db.collection('paymentAllocations').where('communityId','==',f.C).get();
  assert.equal(allocations.size,1); assert.equal(allocations.docs[0].data().amountMinor,25000);
  assert.equal((await f.read(`bills/${results[0].billId}`)).outstandingAmountMinor,0);
});
run('F1 real transactions: cancellation versus verification cannot leave unpaid collectible charges',async()=>{
  const f=await fixture(db),b=await f.create();
  const [cancelled,verified]=await Promise.allSettled([f.cancel(b.bookingId),f.verify(b.bookingId)]);
  assert.equal(cancelled.status,'fulfilled');
  const booking=await f.read(`bookings/${b.bookingId}`);
  assert.equal(booking.status,'cancelled');
  const payments=await db.collection('paymentTransactions').where('communityId','==',f.C).get();
  if(verified.status==='fulfilled'){assert.equal(booking.paymentStatus,'paid');assert.equal(payments.size,1);}
  else {assert.match(verified.reason.message,/manual_reconciliation_required/);assert.equal(payments.size,0);}
});
run('F1 real transactions: expiry rejects settlement and releases capacity without cleanup',async()=>{
  const f=await fixture(db),b=await f.create(); f.clock(b.reservationExpiresAtMs);
  const outcomes=await Promise.allSettled([f.expire(b.bookingId),f.verify(b.bookingId)]);
  assert.equal(outcomes[0].status,'fulfilled');assert.equal(outcomes[1].status,'rejected');
  assert.match(outcomes[1].reason.message,/manual_reconciliation_required/);
  assert.equal((await db.collection('bills').where('communityId','==',f.C).get()).size,0);
  assert.equal((await f.availability()).dates['2030-01-15'].fullyBooked,false);
});
run('F1 real transactions: competing reservations preserve single-slot capacity',async()=>{
  const f=await fixture(db);
  const results=await Promise.allSettled([f.create(),f.create()]);
  assert.equal(results.filter(r=>r.status==='fulfilled').length,1);
  assert.equal((await db.collection('bookings').where('communityId','==',f.C).get()).size,1);
});
run('F1 real transactions: a commit failure rolls back bill, invoice, ledger and booking',async()=>{
  const f=await fixture(db),b=await f.create();
  const billId=additionalBillId(f.C,`facility_${b.bookingId}`);
  await db.collection(`bills/${billId}/revisions`).doc('revision_1').set({orphan:true});
  await assert.rejects(f.verify(b.bookingId));
  for(const collection of ['bills','paymentTransactions','paymentAllocations','paymentSettlementsV2','invoiceCounters']) {
    assert.equal((await db.collection(collection).where('communityId','==',f.C).get()).size,0);
  }
  assert.equal((await f.read(`bookings/${b.bookingId}`)).paymentStatus,'awaiting_payment');
});
for(const rules of ['firestore.rules','deployment/storage-minimal/firestore.rules']) run(`F1 rules ${rules}: prevent client lifecycle bypass while preserving legacy Admin writes`,async()=>{
  const [host,port]=process.env.FIRESTORE_EMULATOR_HOST.split(':');
  const env=await initializeTestEnvironment({projectId:'demo-hominode-facility-f1',firestore:{host,port:Number(port),rules:fs.readFileSync(rules,'utf8')}});
  try {
    const f=await fixture(db),b=await f.create();
    const admin=env.authenticatedContext(f.A,auth(f.A).token).firestore();
    const resident=env.authenticatedContext(f.R,auth(f.R).token).firestore();
    for(const client of [admin,resident]) {
      const ref=client.collection('bookings').doc(b.bookingId);
      await assertSucceeds(ref.get());
      for(const patch of [{status:'approved'},{status:'confirmed',paymentStatus:'paid'},{amountMinor:1},
        {facilityFinancialVersion:null},{facilityBillId:'forged'},{status:'cancelled'}]) await assertFails(ref.update(patch));
      await assertFails(ref.delete());
      const replacement=Object.fromEntries(Object.entries(await f.read(`bookings/${b.bookingId}`)).map(([key,value])=>[key,value?.toDate ? value.toDate() : value]));delete replacement.facilityFinancialVersion;
      await assertFails(ref.set(replacement));
    }
    await assertFails(admin.collection('bookings').doc(`forged-${b.bookingId}`).set({communityId:f.C,userId:f.R,facilityFinancialVersion:1,status:'confirmed'}));
    const legacy=admin.collection('bookings').doc(`legacy-${b.bookingId}`);
    await assertFails(legacy.set({communityId:f.C,userId:f.R,status:'pending'}));
    await f.ref(`bookings/legacy-${b.bookingId}`).set({communityId:f.C,userId:f.R,status:'pending'});
    await assertSucceeds(legacy.update({status:'approved'}));
    await assertFails(legacy.update({facilityFinancialVersion:1}));
    await assertSucceeds(legacy.delete());
    // Settled financial documents also remain server-owned.
    const paid=await f.verify(b.bookingId);
    for(const path of [`bills/${paid.billId}`,`paymentTransactions/${paid.transactionId}`]) {
      await assertFails(admin.doc(path).update({amountMinor:1}));await assertFails(admin.doc(path).delete());
    }
  } finally {await env.cleanup();}
});

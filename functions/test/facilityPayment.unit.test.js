const test = require('node:test');
const assert = require('node:assert/strict');
const {Timestamp} = require('firebase-admin/firestore');
const {fixture,auth} = require('./helpers/facility_payment_fixture');
const ledger = require('../src/billing_v2_ledger');
const {createAdditionalBillCore} = require('../src/billing_additional');
const {getResidentBillingV2ReceiptCore:receipt} = require('../src/billing_v2_receipt');
const {getResidentBillingV2StatementCore:statement} = require('../src/billing_v2_resident_statement');
const {getBillingV2FinancialReportCore:report} = require('../src/billing_v2_reports');
const {bookingStart} = require('../src/facility_reservation');
const financial = db => [...db.values].filter(([path])=> /^(bills|paymentTransactions|paymentAllocations|paymentSettlementsV2|invoiceCounters)\//.test(path));
test('free bookings confirm with no financial records; paid bookings hold without bills', async()=>{
  const f=await fixture();
  await f.ref(`amenities/${f.M}`).update({isFree:true});
  const free=await f.create();
  assert.equal(free.status,'confirmed'); assert.equal(free.paymentStatus,'not_required');
  assert.equal(financial(f.db).length,0);
  await assert.rejects(f.verify(free.bookingId),/Only new paid/);
  await f.cancel(free.bookingId);
  await f.ref(`amenities/${f.M}`).update({isFree:false});
  const paid=await f.create();
  assert.equal(paid.status,'pending'); assert.equal(paid.paymentStatus,'awaiting_payment');
  assert.equal(paid.reservationExpiresAtMs,Math.min(f.now()+10800000,Date.parse('2030-01-15T02:00:00Z')));
  assert.equal(financial(f.db).length,0);
});
for(const method of ['cash','bank_transfer','upi']) test(`${method}: atomic paid ad_hoc bill, invoice, receipt and report reconcile`,async()=>{
  const f=await fixture(), b=await f.create();
  const result=await f.verify(b.bookingId,{paymentMethod:method,paymentReference:method==='cash'?null:`bank-${method}`});
  const booking=await f.read(`bookings/${b.bookingId}`), bill=await f.read(`bills/${result.billId}`);
  assert.equal(booking.status,'confirmed'); assert.equal(booking.paymentStatus,'paid');
  assert.equal(bill.paidAmountMinor,25000); assert.equal(bill.creditAppliedMinor,0); assert.equal(bill.outstandingAmountMinor,0);
  assert.equal(bill.status,'paid'); assert.equal(bill.billingKind,'ad_hoc'); assert.equal(bill.invoiceNumber,`HN-${f.C}-2030-000001`);
  assert.equal([...f.db.values.keys()].filter(p=>p.startsWith('paymentAllocations/')).length,1);
  assert.equal([...f.db.values.keys()].filter(p=>p.startsWith('paymentProofsV2/')).length,0);
  assert.equal([...f.db.values.keys()].filter(p=>p.startsWith('auditLogs/')).length,1);
  const r=await receipt({db:f.db,auth:auth(f.R),data:{transactionId:result.transactionId}});
  assert.equal(r.method,method); assert.equal(r.moneyReceivedMinor,25000); assert.equal(r.allocatedAmountMinor,25000);
  const s=await statement({db:f.db,auth:auth(f.R),now:f.now,data:{billingPeriod:'2030-01'}});
  assert.equal(s.summary.billedMinor,25000); assert.equal(s.summary.paidAllocationMinor,25000); assert.equal(s.summary.outstandingMinor,0);
  const rep=await report({db:f.db,auth:auth(f.A),now:f.now,data:{communityId:f.C,billingPeriod:'2030-01'}});
  assert.equal(rep.collectionActivity.totalReceivedMinor,25000); assert.equal(rep.liabilitySummary.paidAllocationMinor,25000);
});
test('preexisting credit and unrelated dues stay unchanged through settlement',async()=>{
  const f=await fixture();
  const additional=await createAdditionalBillCore({db:f.db,auth:auth(f.A),now:f.now,data:{communityId:f.C,flatId:f.F,billingPeriod:'2030-01',dueDate:'2030-01-20',
    reason:'Maintenance',idempotencyKey:'maintenance-1',chargeLines:[{lineId:'maintenance',code:'maintenance',amountMinor:10000}]}});
  const scope={communityId:f.C,residentId:f.R,currency:'INR'};
  const credit=ledger.buildCreditEntry({...scope,eventType:'issued',sourceType:'payment_excess',sourceId:'old-payment',transactionId:'old-payment',amountMinor:5000,createdAt:f.now()});
  await f.ref(`residentCreditEntries/${credit.id}`).set(credit);
  const account=ledger.buildResidentFinancialAccount({...scope,createdAt:f.now()});
  await f.ref(`residentFinancialAccounts/${account.id}`).set({...account,availableCreditMinor:5000});
  const before=await f.read(`bills/${additional.billId}`);
  const b=await f.create(); await f.verify(b.bookingId);
  assert.deepEqual(await f.read(`bills/${additional.billId}`),before);
  assert.equal((await f.read(`residentFinancialAccounts/${account.id}`)).availableCreditMinor,5000);
  assert.equal([...f.db.values.keys()].filter(p=>p.startsWith('residentCreditEntries/')).length,1);
});
test('concurrent verification and different request keys settle once; changed terms conflict',async()=>{
  const f=await fixture(),b=await f.create();
  const results=await Promise.all(['key-1','key-2'].map(idempotencyKey=>f.verify(b.bookingId,{idempotencyKey})));
  assert.equal(results[0].transactionId,results[1].transactionId); assert.equal(results[1].alreadyCompleted,true);
  assert.equal([...f.db.values.keys()].filter(p=>p.startsWith('paymentTransactions/')).length,1);
  assert.equal([...f.db.values.keys()].filter(p=>p.startsWith('invoiceCounters/')).map(p=>f.db.values.get(p).lastSequence)[0],1);
  await assert.rejects(f.verify(b.bookingId,{paymentReference:'changed'}),/idempotency_conflict/);
});
test('expiry releases capacity without a cleanup job, and near-start holds expire at start',async()=>{
  const f=await fixture();f.clock(f.now()-7200000);const b=await f.create();
  assert.equal(b.reservationExpiresAtMs,f.now()+10800000);
  f.clock(b.reservationExpiresAtMs-1);
  assert.equal((await f.availability()).dates['2030-01-15'].fullyBooked,true);
  f.clock(b.reservationExpiresAtMs);
  assert.equal((await f.availability()).dates['2030-01-15'].fullyBooked,false);
  await assert.rejects(f.verify(b.bookingId),/manual_reconciliation_required/);
  assert.equal((await f.read(`bookings/${b.bookingId}`)).status,'expired');
  const next=await f.create(); assert.equal(next.reservationExpiresAtMs,Date.parse('2030-01-15T02:00:00Z'));
  assert.equal(financial(f.db).length,0);
});
test('unpaid cancellation and expiry serialize with verification and create no financial records',async()=>{
  const f=await fixture(),b=await f.create();
  const [cancelled,settled]=await Promise.allSettled([f.cancel(b.bookingId),f.verify(b.bookingId)]);
  assert.equal(cancelled.status,'fulfilled'); assert.equal(settled.status,'rejected');
  assert.match(settled.reason.message,/manual_reconciliation_required/); assert.equal(financial(f.db).length,0);
  const b2=await f.create(); f.clock(b2.reservationExpiresAtMs);
  const results=await Promise.allSettled([f.expire(b2.bookingId),f.verify(b2.bookingId)]);
  assert.equal(results[0].status,'fulfilled'); assert.equal(results[1].status,'rejected'); assert.equal(financial(f.db).length,0);
});
test('settlement winning cancellation retains the paid receipt and does not refund',async()=>{
  const f=await fixture(),b=await f.create();
  await Promise.all([f.verify(b.bookingId),f.adminCancel(b.bookingId)]);
  const saved=await f.read(`bookings/${b.bookingId}`); assert.equal(saved.status,'cancelled'); assert.equal(saved.paymentStatus,'paid');
  assert.equal([...f.db.values.keys()].filter(p=>p.startsWith('paymentTransactions/')).length,1);
});
test('authorization, amount, attestation, bank reference and legacy scope fail closed',async()=>{
  const f=await fixture(),b=await f.create();
  await f.ref('admins/foreign-admin').set({uid:'foreign-admin',role:'admin',isActive:true,authorizedCommunityIds:['FOREIGN']});
  await f.ref('admins/revoked-admin').set({uid:'revoked-admin',role:'admin',isActive:false,authorizedCommunityIds:[f.C]});
  for(const caller of [null,auth(f.R),auth('unknown'),auth('foreign-admin'),auth('revoked-admin')]) await assert.rejects(f.verify(b.bookingId,{},caller));
  for(const patch of [{amountMinor:1},{paymentReceived:false},{paymentMethod:'upi'},{paymentMethod:'bank_transfer'}]) await assert.rejects(f.verify(b.bookingId,patch));
  await f.ref(`bookings/${b.bookingId}`).update({facilityFinancialVersion:0});
  await assert.rejects(f.verify(b.bookingId),/Only new paid/); assert.equal(financial(f.db).length,0);
});
test('bank reference guards prevent duplicate receipt across bookings',async()=>{
  const f=await fixture(),b=await f.create(); await f.verify(b.bookingId,{paymentMethod:'upi',paymentReference:'same-ref'}); await f.adminCancel(b.bookingId);
  const other=await f.create(); await assert.rejects(f.verify(other.bookingId,{paymentMethod:'bank_transfer',paymentReference:'SAME-REF'}),/duplicate_(bank_credit|payment_reference)/);
  assert.equal((await f.read(`bookings/${other.bookingId}`)).paymentStatus,'awaiting_payment');
  assert.equal([...f.db.values.keys()].filter(p=>p.startsWith('paymentTransactions/')).length,1);
});
test('invoice failure rolls back every financial and booking write',async()=>{
  const f=await fixture(),b=await f.create();
  const {invoiceCounterId}=require('../src/invoice_numbering');
  await f.ref(`invoiceCounters/${invoiceCounterId(f.C,2030)}`).set({communityId:f.C,year:2030,lastSequence:999999});
  await assert.rejects(f.verify(b.bookingId),/Invoice sequence exhausted or invalid/); assert.equal(financial(f.db).length,1);
  assert.equal((await f.read(`bookings/${b.bookingId}`)).paymentStatus,'awaiting_payment');
});
test('paid slot clock handling rejects gaps, folds and unconfigured starts',()=>{
  assert.throws(()=>bookingStart('2030-01-15','Morning','Asia/Manila'),/clock start/);
  assert.throws(()=>bookingStart('2030-03-10','2:30 AM - 3:30 AM','America/New_York'),/ambiguous or skipped/);
  assert.throws(()=>bookingStart('2030-11-03','1:30 AM - 2:30 AM','America/New_York'),/ambiguous or skipped/);
});
test('later monthly issuance skips the fully settled facility charge and preserves maintenance credit policy',async()=>{
  const {createMonthlyBillingBatchV2Core}=require('../src/billing_batch');
  const f=await fixture(), b=await f.create(), paid=await f.verify(b.bookingId);
  const before=await f.read(`bills/${paid.billId}`);
  const scope={communityId:f.C,residentId:f.R,currency:'INR'};
  const accountId=ledger.residentFinancialAccountId(scope);
  const credit=ledger.buildCreditEntry({...scope,eventType:'issued',sourceType:'payment_excess',sourceId:'excess-source',transactionId:'excess-source',amountMinor:5000,createdAt:f.now()});
  await f.ref(`residentCreditEntries/${credit.id}`).set(credit);
  await f.ref(`residentFinancialAccounts/${accountId}`).update({availableCreditMinor:5000});
  await createMonthlyBillingBatchV2Core({db:f.db,auth:auth(f.A),now:f.now,data:{communityId:f.C,scope:'community',billingPeriod:'2030-02',idempotencyKey:'monthly-f1-regression',dueDate:'2030-02-15',chargeLines:[{lineId:'maintenance',code:'maintenance',amountMinor:180000}]}});
  assert.deepEqual(await f.read(`bills/${paid.billId}`),before);
  assert.equal((await f.read(`residentFinancialAccounts/${accountId}`)).availableCreditMinor,0);
  const applications=[...f.db.values.values()].filter(e=>e.eventType==='applied');
  assert.equal(applications.length,1);assert.notEqual(applications[0].billId,paid.billId);
});
test('a deadline crossed during verification still creates no financial records',async()=>{
  const {verifyFacilityPaymentCore}=require('../src/facility_payment');
  const f=await fixture(),b=await f.create();let checks=0;
  await assert.rejects(verifyFacilityPaymentCore({db:f.db,auth:auth(f.A),now:()=>++checks===1?f.now():b.reservationExpiresAtMs,
    data:{bookingId:b.bookingId,amountMinor:25000,paymentMethod:'cash',receivedAtMs:f.now(),paymentReceived:true}}),/manual_reconciliation_required/);
  assert.equal(financial(f.db).length,0);
});
test('community-wide bank guard blocks a reused reference for a different resident account',async()=>{
  const {createAmenityBookingCore}=require('../src/amenity_booking');
  const f=await fixture(),b=await f.create();
  await f.verify(b.bookingId,{paymentMethod:'bank_transfer',paymentReference:'shared-bank-credit'}); await f.adminCancel(b.bookingId);
  const other=`other-${f.R}`;
  await f.ref(`users/${other}`).set({...await f.read(`users/${f.R}`),uid:other});
  const second=await createAmenityBookingCore({db:f.db,auth:auth(other),now:f.now,data:{amenityId:f.M,dateMs:f.now(),timeSlot:'10:00 AM - 11:00 AM'}});
  await assert.rejects(f.verify(second.bookingId,{paymentMethod:'upi',paymentReference:'SHARED-BANK-CREDIT'}),/duplicate_bank_credit/);
  assert.equal([...f.db.values.keys()].filter(p=>p.startsWith('paymentTransactions/')).length,1);
});
test('unrelated inconsistent bills fail closed without financial writes',async()=>{
  const f=await fixture(),b=await f.create();
  await f.ref('bills/corrupt-existing').set({schemaVersion:2,communityId:f.C,residentId:f.R,billingKind:'ad_hoc'});
  await assert.rejects(f.verify(b.bookingId),/additional_bill_identity_mismatch/);
  assert.equal([...f.db.values.keys()].filter(p=>p.startsWith('paymentTransactions/')).length,0);
});

test('facility settlement issues a document ID invoice without any community code or registry',async()=>{
  const f=await fixture();
  const community=await f.read(`communities/${f.C}`);
  await f.ref(`communityInvoiceCodes/${community.communityCode}`).delete();
  delete community.communityCode;
  await f.ref(`communities/${f.C}`).set(community);
  const b=await f.create(), result=await f.verify(b.bookingId);
  assert.equal(result.invoiceNumber,`HN-${f.C}-2030-000001`);
  assert.equal((await f.read(`bookings/${b.bookingId}`)).paymentStatus,'paid');
  assert.equal(Object.hasOwn(await f.read(`communities/${f.C}`),'communityCode'),false);
  assert.equal([...f.db.values.keys()].some(path=>path.startsWith('communityInvoiceCodes/')),false);
});

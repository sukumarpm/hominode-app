const test=require('node:test'),assert=require('node:assert/strict');
const {fixture,auth}=require('./helpers/facility_payment_fixture');
const {prepareFacilityPaymentCore:prepare,reportFacilityPaymentCore:report,rejectFacilityPaymentReportCore:reject}=require('../src/facility_payment_report');
const {recordFacilityRefundCore:refund,confirmFacilityCancellationCore:cancel}=require('../src/facility_refund');
const {rescheduleAmenityBookingCore:move}=require('../src/amenity_booking');
async function setup(){const f=await fixture(),b=await f.create();return {...f,b,report:(patch={},caller=auth(f.R))=>report({db:f.db,auth:caller,now:f.now,data:{bookingId:b.bookingId,transactionReference:'UTR-123',...patch}})};}
test('server preparation uses trusted amount, community and stable reference',async()=>{
 const f=await setup();await f.ref(`communityPaymentConfigs/${f.C}`).set({directUpi:{enabled:true,vpa:'community@upi',payeeName:'Community'}});
 const args={db:f.db,auth:auth(f.R),now:f.now,data:{bookingId:f.b.bookingId}};const a=await prepare(args),b=await prepare(args);assert.equal(a.paymentReference,b.paymentReference);const u=new URL(a.paymentUri);assert.equal(u.searchParams.get('am'),'250.00');assert.equal(u.searchParams.get('pa'),'community@upi');await assert.rejects(prepare({...args,auth:auth('foreign')}));
});
test('timely payment report protects capacity after three hours and permits Admin verification',async()=>{
 const f=await fixture();f.clock(f.now()-7200000);const b=await f.create();
 const args={db:f.db,auth:auth(f.R),now:f.now,data:{bookingId:b.bookingId,transactionReference:'UTR-123'}};
 await report(args);
 const original=await f.read(`bookings/${b.bookingId}`);
 f.clock(b.reservationExpiresAtMs+60000);
 const expired=await f.expire(b.bookingId);
 assert.equal(expired.changed,false);
 assert.equal((await f.read(`bookings/${b.bookingId}`)).status,'pending');
 assert.equal((await f.availability()).dates['2030-01-15'].slots['10:00 AM - 11:00 AM'].available,false);
 assert.equal((await report(args)).alreadyReported,true);
 assert.equal((await f.read(`bookings/${b.bookingId}`)).paymentReport.reportedAtMs,original.paymentReport.reportedAtMs);
 await f.verify(b.bookingId);
 assert.equal((await f.read(`bookings/${b.bookingId}`)).status,'confirmed');
});
test('Admin can reject a reported payment after three hours and release the slot',async()=>{
 const f=await fixture();f.clock(f.now()-7200000);const b=await f.create();
 await report({db:f.db,auth:auth(f.R),now:f.now,data:{bookingId:b.bookingId,transactionReference:'UTR-123'}});
 f.clock(b.reservationExpiresAtMs+60000);
 await reject({db:f.db,auth:auth(f.A),now:f.now,data:{bookingId:b.bookingId,reason:'Not received'}});
 assert.equal((await f.availability()).dates['2030-01-15'].slots['10:00 AM - 11:00 AM'].available,true);
});
test('late reports and verification are blocked at deadline and 100ms after it',async()=>{
 for(const delta of [0,100]){
  const f=await setup();f.clock(f.b.reservationExpiresAtMs+delta);await assert.rejects(f.report(),/expired/);
  await assert.rejects(f.verify(f.b.bookingId,{recordLateReceipt:true}),/reconciliation/);
  assert.equal((await f.read(`bookings/${f.b.bookingId}`)).status,'expired');
  assert.equal((await f.read(`bookings/${f.b.bookingId}`)).paymentReport,undefined);
  assert.equal((await f.availability()).dates['2030-01-15'].slots['10:00 AM - 11:00 AM'].available,true);
  assert.equal([...f.db.values.keys()].filter(k=>k.startsWith('paymentTransactions/')||k.startsWith('bills/')).length,0);
 }
});
test('reports require ownership; only Admin can reject; rejected reports release hold',async()=>{
 const f=await setup();await assert.rejects(f.report({},auth('foreign')));await f.report();const args={db:f.db,auth:auth(f.A),now:f.now,data:{bookingId:f.b.bookingId,reason:'Reference not received'}};await assert.rejects(reject({...args,auth:auth(f.R)}));await reject(args);assert.equal((await f.availability()).dates['2030-01-15'].slots['10:00 AM - 11:00 AM'].available,true);
});
test('paid cancellation requests retain slot and refund plus cancellation commits once',async()=>{
 const f=await setup();const paid=await f.verify(f.b.bookingId);await require('../src/amenity_booking').cancelAmenityBookingCore({db:f.db,auth:auth(f.R),now:f.now,data:{bookingId:f.b.bookingId,reason:'Unable to attend'}});assert.equal((await f.read(`bookings/${f.b.bookingId}`)).status,'confirmed');assert.equal((await f.read(`bookings/${f.b.bookingId}`)).cancellationStatus,'requested');const refund={transactionId:paid.transactionId,amountMinor:5000,reason:'Exceptional cancellation refund',payoutMethod:'cash',payoutAtMs:f.now(),payoutReference:'voucher',fundingSource:'community',communityFundsConfirmed:true,payoutCompleted:true,idempotencyKey:'r'};const args={db:f.db,auth:auth(f.A),now:f.now,data:{bookingId:f.b.bookingId,refund}};await assert.rejects(cancel({...args,data:{...args.data,refund:{...refund,amountMinor:30000}}}));assert.equal((await f.read(`bookings/${f.b.bookingId}`)).status,'confirmed');await cancel(args);await cancel(args);assert.equal((await f.read(`bookings/${f.b.bookingId}`)).status,'cancelled');assert.equal((await f.read(`bills/${paid.billId}`)).status,'paid');assert.equal([...f.db.values.keys()].filter(p=>p.startsWith('facilityRefundTransactions/')).length,1);
});
test('unpaid and reported paid bookings cannot reschedule',async()=>{const f=await setup();const args={db:f.db,auth:auth(f.R),now:f.now,data:{bookingId:f.b.bookingId,dateMs:f.now(),timeSlot:'10:00 AM - 11:00 AM'}};await assert.rejects(move(args),/verified payment/);await f.report();await assert.rejects(move(args),/verified payment/);});
test('private payment and refund proofs allow only booking resident and authorized Admin',async()=>{
 const {setup,auth:caller,jpeg,nowMs}=require('./helpers/storage_images_fixture');
 const {prepareStorageImageUploadCore:prepareImage,readStorageImageCore:readImage}=require('../src/storage_images');
 for(const feature of ['facility_payment','facility_refund']){
  const s=setup();s.db.values.set('bookings/booking',{communityId:'A',userId:'r',status:'pending',facilityFinancialVersion:1,paymentStatus:'awaiting_payment',reservationExpiresAt:require('firebase-admin/firestore').Timestamp.fromMillis(nowMs+10800000)});
  const uid=feature==='facility_payment'?'r':'a';
  const pending=await prepareImage({...s.context,auth:caller(uid),data:{feature,resourceId:'booking',contentType:'image/jpeg',size:jpeg.length}});
  s.upload(pending);const ready=await s.finish(pending);
  for(const user of ['r','a']){const result=await readImage({...s.context,auth:caller(user),data:{assetId:ready.assetId}});assert.equal(result.assetId,ready.assetId);assert.ok(result.base64);}
  await assert.rejects(readImage({...s.context,auth:caller('other'),data:{assetId:ready.assetId}}));
  s.db.values.get('admins/a').authorizedCommunityIds=['B'];await assert.rejects(readImage({...s.context,auth:caller('a'),data:{assetId:ready.assetId}}));
  assert.equal(s.files.get(ready.storagePath).metadata.metadata.firebaseStorageDownloadTokens,undefined);
 }
});
test('a cancelled reservation cannot accept a new payment report',async()=>{
 const f=await setup();await f.cancel(f.b.bookingId);await assert.rejects(f.report(),/expired or closed/);
 const b=await f.read(`bookings/${f.b.bookingId}`);assert.equal(b.status,'cancelled');assert.equal(b.paymentReport,undefined);
 assert.equal((await f.availability()).dates['2030-01-15'].slots['10:00 AM - 11:00 AM'].available,true);
});
test('legacy late receipt flag cannot settle a reassigned slot',async()=>{
 const f=await fixture();f.clock(f.now()-7200000);const b=await f.create();f.clock(b.reservationExpiresAtMs+100);const other=await f.create();
 await assert.rejects(f.verify(b.bookingId,{recordLateReceipt:true,idempotencyKey:'first'}),/reconciliation/);
 await assert.rejects(f.verify(b.bookingId,{recordLateReceipt:true,idempotencyKey:'second'}),/reconciliation/);
 assert.equal((await f.read(`bookings/${b.bookingId}`)).status,'expired');
 assert.equal((await f.read(`bookings/${other.bookingId}`)).status,'pending');
 assert.equal([...f.db.values.keys()].filter(k=>k.startsWith('paymentTransactions/')).length,0);
});
test('reported holds release at deadline and preserve reporting history',async()=>{
 const f=await setup();await f.report();f.clock(Date.parse('2030-01-15T02:00:00Z'));assert.equal((await f.availability()).dates['2030-01-15'].slots['10:00 AM - 11:00 AM'].available,true);await assert.rejects(f.verify(f.b.bookingId),/reconciliation/);assert.equal((await f.read(`bookings/${f.b.bookingId}`)).paymentReport.transactionReference,'UTR-123');
});
test('payment completed after deadline cannot confirm even with a timely resident report',async()=>{const f=await setup();await f.report();f.clock(f.b.reservationExpiresAtMs+60000);await assert.rejects(f.verify(f.b.bookingId,{receivedAtMs:f.now()}),/reconciliation/);assert.equal((await f.read(`bookings/${f.b.bookingId}`)).status,'expired');});
test('cross-period verified receipts and refunds appear in actual collection and payout months without reopening dues',async()=>{
 const f=await setup(),receivedAtMs=f.now();const paid=await f.verify(f.b.bookingId,{receivedAtMs});f.clock(Date.parse('2030-02-01T00:00:00Z'));
 await refund({db:f.db,auth:auth(f.A),now:f.now,data:{bookingId:f.b.bookingId,transactionId:paid.transactionId,amountMinor:5000,reason:'Exceptional return',payoutMethod:'cash',payoutAtMs:f.now(),payoutReference:'feb-voucher',fundingSource:'community',communityFundsConfirmed:true,payoutCompleted:true,idempotencyKey:'feb-refund'}});
 const {getResidentBillingV2StatementCore:statement}=require('../src/billing_v2_resident_statement');
 const jan=await statement({db:f.db,auth:auth(f.R),now:f.now,data:{billingPeriod:'2030-01',includeFacilityRefunds:true}}),feb=await statement({db:f.db,auth:auth(f.R),now:f.now,data:{billingPeriod:'2030-02',includeFacilityRefunds:true}});
 assert.equal(jan.facilityRefundActivity.grossReceivedMinor,25000);assert.equal(feb.facilityRefundActivity.facilityRefundsMinor,5000);assert.equal(feb.facilityRefundActivity.netCollectionsMinor,-5000);assert.equal(feb.summary.outstandingMinor,0);assert.equal(feb.summary.availableCreditMinor,0);assert.equal(feb.bills[0].status,'paid');
 const {getBillingV2FinancialReportCore:report}=require('../src/billing_v2_reports');const collections=await report({db:f.db,auth:auth(f.A),now:f.now,data:{communityId:f.C,billingPeriod:'2030-01',includeFacilityRefunds:true}});assert.equal(collections.collectionActivity.totalReceivedMinor,25000);
});
test('legacy paid cancellation requests can be confirmed without creating retrospective financial records',async()=>{
 const f=await setup();await f.ref(`bookings/${f.b.bookingId}`).update({facilityFinancialVersion:0,paymentStatus:'paid',status:'confirmed'});await f.cancel(f.b.bookingId);await f.adminCancel(f.b.bookingId);assert.equal((await f.read(`bookings/${f.b.bookingId}`)).status,'cancelled');assert.equal([...f.db.values.keys()].filter(k=>k.startsWith('bills/')||k.startsWith('paymentTransactions/')).length,0);await assert.rejects(f.verify(f.b.bookingId,{recordLateReceipt:true}),/Only new paid/);
});
test('free named-slot bookings can reschedule without payment or financial entries',async()=>{
 const f=await fixture();await f.ref(`amenities/${f.M}`).update({isFree:true,pricePerDay:0,timeSlots:['Morning','Evening']});const b=await f.create({dateMs:f.now()+86400000,timeSlot:'Morning'});await move({db:f.db,auth:auth(f.R),now:f.now,data:{bookingId:b.bookingId,dateMs:f.now()+2*86400000,timeSlot:'Evening'}});const current=await f.read(`bookings/${b.bookingId}`);assert.equal(current.timeSlot,'Evening');assert.equal(current.paymentStatus,'not_required');assert.equal([...f.db.values.keys()].filter(k=>k.startsWith('bills/')).length,0);
});

test('expired reported hold cannot create a new cancellation request',async()=>{
 const f=await setup();await f.report();
 f.clock(Date.parse('2030-01-15T02:00:00Z'));
 const result=await f.cancel(f.b.bookingId), saved=await f.read(`bookings/${f.b.bookingId}`);
 assert.equal(result.status,'expired');
 assert.equal(saved.status,'expired');
 assert.notEqual(saved.cancellationStatus,'requested');
 assert.equal(saved.paymentReport.transactionReference,'UTR-123');
 assert.equal((await f.availability()).dates['2030-01-15'].slots['10:00 AM - 11:00 AM'].available,true);
});

test('expired reservation rejects preparing and completing payment proof',async()=>{
 const {setup,auth:caller,jpeg,nowMs}=require('./helpers/storage_images_fixture');
 const {prepareStorageImageUploadCore:prepareImage}=require('../src/storage_images');
 const {Timestamp}=require('firebase-admin/firestore');
 const s=setup(),path='bookings/booking';
 s.db.values.set(path,{communityId:'A',userId:'r',status:'pending',facilityFinancialVersion:1,paymentStatus:'awaiting_payment',reservationExpiresAt:Timestamp.fromMillis(nowMs+100)});
 const args={...s.context,auth:caller('r'),data:{feature:'facility_payment',resourceId:'booking',contentType:'image/jpeg',size:jpeg.length}};
 const pending=await prepareImage(args);s.upload(pending);
 await assert.rejects(prepareImage({...args,now:()=>nowMs+100}),/no longer eligible/);
 await assert.rejects(s.finish(pending,{now:()=>nowMs+100}),/no longer eligible/);
});

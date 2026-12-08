const test=require('node:test');const assert=require('node:assert/strict');
const {fixture,auth}=require('./helpers/facility_payment_fixture');
const {recordFacilityRefundCore:record}=require('../src/facility_refund');
const {getBillingV2FinancialReportCore:monthly,getBillingV2DetailedReportCore:detailed}=require('../src/billing_v2_reports');
const {getResidentBillingV2StatementCore:statement}=require('../src/billing_v2_resident_statement');
const {getResidentBillingV2ReceiptCore:receipt}=require('../src/billing_v2_receipt');
async function setup(){const f=await fixture();const b=await f.create();const paid=await f.verify(b.bookingId);
 return {...f,b,paid,refund:(patch={},caller=auth(f.A))=>record({db:f.db,auth:caller,now:f.now,data:{bookingId:b.bookingId,transactionId:paid.transactionId,amountMinor:5000,
 reason:'Exceptional Admin decision',payoutMethod:'cash',payoutAtMs:f.now(),payoutReference:'voucher-1',fundingSource:'community',communityFundsConfirmed:true,payoutCompleted:true,idempotencyKey:'refund-1',...patch}})};}
const original=f=>[...f.db.values].filter(([p])=>/^(bills|paymentTransactions|paymentAllocations|paymentSettlementsV2|residentFinancialAccounts|residentCreditEntries)\//.test(p));
test('partial then remaining refund preserve all original financial records and paid status',async()=>{
 const f=await setup(),before=original(f),r=await receipt({db:f.db,auth:auth(f.R),data:{transactionId:f.paid.transactionId}});
 await f.refund();await f.refund({amountMinor:20000,payoutReference:'voucher-2',idempotencyKey:'refund-2'});
 assert.deepEqual(original(f),before);assert.equal((await f.read(`bills/${f.paid.billId}`)).status,'paid');
 assert.deepEqual(await receipt({db:f.db,auth:auth(f.R),data:{transactionId:f.paid.transactionId}}),r);
 await assert.rejects(f.refund({amountMinor:1,payoutReference:'voucher-3',idempotencyKey:'refund-3'}),/Cumulative refunds/);
 assert.equal([...f.db.values.keys()].filter(p=>p.startsWith('facilityRefundTransactions/')).length,2);
});
for(const payoutMethod of ['cash','bank_transfer','upi'])test(`${payoutMethod} full community-funded refund is recorded once`,async()=>{
 const f=await setup();const r=await f.refund({payoutMethod,amountMinor:25000});
 const saved=await f.read(`facilityRefundTransactions/${r.refundId}`);assert.equal(saved.fundingSource,'community');assert.equal(saved.amountMinor,25000);assert.equal(saved.recordedBy,f.A);
 assert.ok(await f.read(`auditLogs/${r.refundId}`));assert.deepEqual(Object.keys(saved).includes('paymentProofId'),false);
});
test('same key and same payout with different keys deduplicate; changed terms conflict',async()=>{
 const f=await setup();const a=await f.refund();const b=await f.refund();const c=await f.refund({idempotencyKey:'another-key'});
 assert.equal(a.refundId,b.refundId);assert.equal(c.refundId,a.refundId);assert.equal(c.alreadyRecorded,true);
 await assert.rejects(f.refund({amountMinor:6000}),/idempotency conflict/);
 assert.equal([...f.db.values.keys()].filter(p=>p.startsWith('facilityRefundTransactions/')).length,1);
});
test('concurrent partial refunds cannot exceed receipt amount',async()=>{
 const f=await setup();const outcomes=await Promise.allSettled([f.refund({amountMinor:15000}),f.refund({amountMinor:15000,idempotencyKey:'other',payoutReference:'voucher-2'})]);
 assert.equal(outcomes.filter(o=>o.status==='fulfilled').length,1);assert.equal(outcomes.filter(o=>o.status==='rejected').length,1);
});
test('resident, unauthenticated, foreign and revoked Admins cannot record refunds',async()=>{
 const f=await setup();await f.ref('admins/foreign').set({uid:'foreign',role:'admin',isActive:true,authorizedCommunityIds:['FOREIGN']});
 await f.ref('admins/revoked').set({uid:'revoked',role:'admin',isActive:false,authorizedCommunityIds:[f.C]});
 for(const caller of [null,auth(f.R),auth('foreign'),auth('revoked')])await assert.rejects(f.refund({},caller));
 assert.equal([...f.db.values.keys()].filter(p=>p.startsWith('facilityRefundTransactions/')).length,0);
});
test('rejects personal funding, missing attestation, invalid amounts, missing reason and reference',async()=>{
 const f=await setup();for(const patch of [{fundingSource:'personal'},{communityFundsConfirmed:false},{payoutCompleted:false},{amountMinor:0},{amountMinor:-1},{amountMinor:0.5},
 {reason:''},{payoutReference:null},{payoutAtMs:f.now()+1},{payoutAtMs:0}])await assert.rejects(f.refund(patch));
 assert.equal([...f.db.values.keys()].filter(p=>p.startsWith('facilityRefundTransactions/')).length,0);
});
test('unpaid reservations and mismatched receipt IDs fail closed',async()=>{
 const f=await setup();await assert.rejects(f.refund({transactionId:'wrong'}),/verified facility receipts/);
 await f.adminCancel(f.b.bookingId);const unpaid=await f.create();await assert.rejects(f.refund({bookingId:unpaid.bookingId}),/verified facility receipts/);
});
test('monthly and detailed reports preserve gross receipts, separate refunds and calculate net once',async()=>{
 const f=await setup();await f.refund();
 const req={communityId:f.C,billingPeriod:'2030-01'};
 const old=await monthly({db:f.db,auth:auth(f.A),now:f.now,data:req});assert.equal(old.facilityRefundActivity,undefined);
 const result=await monthly({db:f.db,auth:auth(f.A),now:f.now,data:{...req,includeFacilityRefunds:true}});
 assert.equal(result.collectionActivity.totalReceivedMinor,25000);assert.equal(result.facilityRefundActivity.grossReceivedMinor,25000);
 assert.equal(result.facilityRefundActivity.facilityRefundsMinor,5000);assert.equal(result.facilityRefundActivity.netCollectionsMinor,20000);
 assert.equal(result.liabilitySummary.outstandingMinor,0);assert.equal(result.creditPosition.totalAvailableCreditMinor,0);
 const detail=await detailed({db:f.db,auth:auth(f.A),now:f.now,data:{communityId:f.C,fromMs:0,toMs:f.now(),includeFacilityRefunds:true}});
 assert.equal(detail.facilityRefundActivity.netCollectionsMinor,20000);assert.equal(detail.rows[0].facilityRefundActivity.facilityRefundsMinor,5000);
});
test('resident statements link original bill refunds without altering dues or credit',async()=>{
 const f=await setup();const r=await f.refund();
 const s=await statement({db:f.db,auth:auth(f.R),now:f.now,data:{billingPeriod:'2030-01',includeFacilityRefunds:true}});
 assert.equal(s.summary.paidAllocationMinor,25000);assert.equal(s.summary.outstandingMinor,0);assert.equal(s.summary.availableCreditMinor,0);
 assert.equal(s.bills[0].facilityRefunds[0].id,r.refundId);assert.equal(s.facilityRefundActivity.netCollectionsMinor,20000);
});
test('payout-period reporting supports negative net collections and retains cross-period bill links',async()=>{
 const f=await setup();f.clock(Date.parse('2030-02-01T00:00:00Z'));await f.refund();
 const feb=await monthly({db:f.db,auth:auth(f.A),now:f.now,data:{communityId:f.C,billingPeriod:'2030-02',includeFacilityRefunds:true}});
 assert.equal(feb.collectionActivity.totalReceivedMinor,0);assert.equal(feb.facilityRefundActivity.netCollectionsMinor,-5000);
 const jan=await statement({db:f.db,auth:auth(f.R),now:f.now,data:{billingPeriod:'2030-01',includeFacilityRefunds:true}});
 assert.equal(jan.bills[0].facilityRefunds.length,1);assert.equal(jan.facilityRefundActivity.facilityRefundsMinor,0);
});

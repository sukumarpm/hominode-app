const test = require('node:test');
const assert = require('node:assert/strict');
const {
  recordUnreportedFacilityReceiptCore: record,
  confirmUnreportedFacilityRefundCore: refund,
  listUnreportedFacilityReceiptsCore: list,
  reconciliationActivity,
  requestExpiredFacilityRefundCore: request,
  getExpiredFacilityRefundCore: status,
  listExpiredFacilityRefundsCore: requests,
  rejectExpiredFacilityRefundCore: reject
} = require('../src/facility_unreported_receipt');
const {reportFacilityPaymentCore} = require('../src/facility_payment_report');
const {verifyFacilityPaymentCore} = require('../src/facility_payment');
const nowMs = Date.UTC(2026,11,11,12);
const now = () => nowMs;
const auth = uid => ({uid,token:{phone_number:'+919999999999',firebase:{sign_in_provider:'phone'}}});
function fixture() {
  const booking = {communityId:'QA',userId:'resident',status:'expired',paymentStatus:'awaiting_payment',facilityFinancialVersion:1,amountMinor:25000,reservationExpiresAt:{toMillis:()=>nowMs-1000}};
  const store = new Map([
    ['bookings/booking',{...booking}],
    ['bookings/booking2',{...booking}],
    ['bookings/active',{...booking,status:'pending',reservationExpiresAt:{toMillis:()=>nowMs+1000}}],
    ['admins/admin',{uid:'admin',role:'admin',isActive:true,authorizedCommunityIds:['QA']}],
    ['admins/other',{uid:'other',role:'admin',isActive:true,authorizedCommunityIds:['OTHER']}],
    ['communities/QA',{isActive:true}],
    ['users/resident',{uid:'resident',role:'resident',communityId:'QA',residentType:'owner',approvalStatus:'approved',isActive:true,identityVerified:true,identityVerificationStatus:'verified'}],
  ]);
  function snap(path){return {id:path.split('/').pop(),ref:{path},exists:store.has(path),data:()=>store.get(path)};}
  function query(name,filters=[],limit=Infinity) {
    return {doc: id=>({id,path:name+'/'+id,get:async()=>snap(name+'/'+id)}),
      where:(k,op,v)=>{assert.ok(['==','array-contains'].includes(op));return query(name,[...filters,[k,v,op]],limit);},
      limit:n=>query(name,filters,n),
      get:async()=>({docs:[...store.keys()].filter(p=>p.startsWith(name+'/')&&p.split('/').length===2&&filters.every(([k,v,op])=>op==='array-contains'?Array.isArray(store.get(p)[k])&&store.get(p)[k].includes(v):store.get(p)[k]===v)).slice(0,limit).map(snap)})};
  }
  const db={collection:query,runTransaction:async fn=>{
    const writes=[];let writing=false;
    const tx={get:async ref=>{assert.equal(writing,false,'Firestore reads must precede writes');return ref.get();},
      create:(ref,value)=>{writing=true;writes.push(()=>{assert.equal(store.has(ref.path),false);store.set(ref.path,value);});},
      update:(ref,value)=>{writing=true;writes.push(()=>{assert.ok(store.has(ref.path));store.set(ref.path,{...store.get(ref.path),...value});});}};
    const result=await fn(tx);writes.forEach(write=>write());return result;
  }};
  const receipt={bookingId:'booking',amountMinor:25000,paymentMethod:'upi',paymentReference:'bank-1',receivedAtMs:nowMs-2000,paymentReceived:true,reason:'Unreported payment'};
  const payout={payoutMethod:'upi',payoutReference:'refund-1',payoutAtMs:nowMs-500,payoutCompleted:true,reason:'Full refund'};
  const invoke=(core,data,uid='admin')=>core({db,auth:auth(uid),data,now});
  return {db,store,booking,receipt,payout,invoke};
}
test('expired receipt and full refund preserve booking and ordinary billing records',async()=>{
  const f=fixture();
  const before=f.store.get('bookings/booking');
  const result=await f.invoke(record,f.receipt);
  assert.equal(result.alreadyRecorded,false);
  const row=f.store.get('facilityUnreportedReceipts/'+result.receiptId);
  assert.equal(row.amountMinor,25000);
  assert.equal(row.refund,undefined);
  assert.strictEqual(f.store.get('bookings/booking'),before);
  assert.equal([...f.store.keys()].some(p=>/^(bills|paymentTransactions|paymentSettlementsV2|residentCreditEntries)\//.test(p)),false);
  assert.equal((await f.invoke(record,f.receipt)).alreadyRecorded,true);
  const listResult=await f.invoke(list,{communityId:'QA'});
  assert.equal(listResult.receipts.length,1);
  const out=await f.invoke(refund,{...f.payout,receiptId:result.receiptId});
  assert.equal(out.alreadyRecorded,false);
  assert.equal(f.store.get('facilityUnreportedReceipts/'+result.receiptId).refund.amountMinor,25000);
  assert.equal((await f.invoke(refund,{...f.payout,receiptId:result.receiptId})).alreadyRecorded,true);
  assert.strictEqual(f.store.get('bookings/booking'),before);
});
test('receipt requires authorized community admin and expired reservation',async()=>{
  const f=fixture();
  await assert.rejects(f.invoke(record,f.receipt,'resident'),/authorized active Admin/i);
  await assert.rejects(f.invoke(record,f.receipt,'other'),/authorized active Admin/i);
  await assert.rejects(f.invoke(record,{...f.receipt,bookingId:'active'}),/expired/i);
  await assert.rejects(f.invoke(record,{...f.receipt,paymentReceived:false}),/actual receipt/i);
  await assert.rejects(f.invoke(record,{...f.receipt,receivedAtMs:nowMs+1}),/transaction time/i);
  await assert.rejects(f.invoke(list,{communityId:'QA'},'resident'),/authorized active Admin/i);
});
test('duplicate receipt, normal-payment reference and refund payout are rejected',async()=>{
  const f=fixture();
  const a=await f.invoke(record,f.receipt);
  await assert.rejects(f.invoke(record,{...f.receipt,bookingId:'booking2'}),/already recorded/i);
  f.store.set('paymentTransactions/previous',{communityId:'QA',reference:'BANK-2'});
  await assert.rejects(f.invoke(record,{...f.receipt,paymentReference:'bank-2'}),/already recorded/i);
  const b=await f.invoke(record,{...f.receipt,bookingId:'booking2',paymentReference:'bank-3'});
  await assert.rejects(f.invoke(refund,{...f.payout,receiptId:a.receiptId},'other'),/authorized active Admin/i);
  await assert.rejects(f.invoke(refund,{...f.payout,receiptId:a.receiptId,payoutCompleted:false}),/completed refund/i);
  await assert.rejects(f.invoke(refund,{...f.payout,receiptId:a.receiptId,payoutAtMs:nowMs-3000}),/predate/i);
  await f.invoke(refund,{...f.payout,receiptId:a.receiptId});
  await assert.rejects(f.invoke(refund,{...f.payout,receiptId:b.receiptId}),/already recorded/i);
  await assert.rejects(f.invoke(refund,{...f.payout,receiptId:a.receiptId,payoutReference:'different'}),/already refunded/i);
});
test('monthly reconciliation separates receipt, refund and carried liability',()=>{
  const rows=[{amountMinor:25000,receivedAtMs:Date.UTC(2026,10,30),refund:{amountMinor:25000,payoutAtMs:Date.UTC(2026,11,1)}},
    {amountMinor:10000,receivedAtMs:Date.UTC(2026,11,2)}];
  const period=ms=>new Date(ms).toISOString().slice(0,7);
  assert.deepEqual(reconciliationActivity(rows,period,'2026-11'),{receivedMinor:25000,refundedMinor:0,netMovementMinor:25000,outstandingRefundableMinor:25000,receiptCount:1,refundCount:0});
  assert.deepEqual(reconciliationActivity(rows,period,'2026-12'),{receivedMinor:10000,refundedMinor:25000,netMovementMinor:-15000,outstandingRefundableMinor:10000,receiptCount:1,refundCount:1});
});
test('expired booking rejects new payment report and legacy late settlement',async()=>{
  const f=fixture();
  await assert.rejects(f.invoke(reportFacilityPaymentCore,{bookingId:'booking',transactionReference:'late-payment'},'resident'),/no longer eligible/i);
  await assert.rejects(f.invoke(verifyFacilityPaymentCore,{bookingId:'booking',amountMinor:25000,paymentMethod:'upi',paymentReference:'late-payment',receivedAtMs:nowMs-2000,paymentReceived:true,recordLateReceipt:true}),/manual_reconciliation_required/i);
  assert.equal(f.store.get('bookings/booking').status,'expired');
  assert.equal(f.store.get('bookings/booking').paymentReport,undefined);
});

const claim={bookingId:'booking',amountMinor:25000,paymentMethod:'upi',paymentReference:'bank-1',paidAtMs:nowMs-2000};
test('resident refund request creates no financial records, notifies assigned admins, then follows verified receipt and refund',async()=>{
  const f=fixture(),before=f.store.get('bookings/booking');
  await f.invoke(request,claim,'resident');
  assert.equal((await f.invoke(request,claim,'resident')).alreadyRequested,true);
  assert.strictEqual(f.store.get('bookings/booking'),before);
  assert.equal([...f.store.keys()].filter(p=>p.startsWith('facilityUnreportedReceipts/')).length,0);
  const notifications=()=>[...f.store.entries()].filter(([p])=>p.startsWith('notifications/')).map(([,v])=>v);
  assert.deepEqual(notifications().map(n=>[n.recipientId,n.role,n.eventType]),[['admin','admin','expired_facility_refund_requested']]);
  assert.equal((await f.invoke(status,{bookingId:'booking'},'resident')).request.status,'awaiting_verification');
  assert.equal((await f.invoke(requests,{communityId:'QA'})).requests.length,1);
  const receipt=await f.invoke(record,f.receipt);
  assert.equal((await f.invoke(status,{bookingId:'booking'},'resident')).request.status,'refund_pending');
  await f.invoke(refund,{...f.payout,receiptId:receipt.receiptId});
  const view=(await f.invoke(status,{bookingId:'booking'},'resident')).request;
  assert.equal(view.status,'refunded');
  assert.equal(view.refund.amountMinor,25000);
  assert.deepEqual(notifications().map(n=>n.eventType),['expired_facility_refund_requested','expired_facility_refund_verified','expired_facility_refund_completed']);
  assert.strictEqual(f.store.get('bookings/booking'),before);
});
test('refund request rejects active booking, unauthorized review and duplicate changed claim',async()=>{
  const f=fixture();
  await assert.rejects(f.invoke(request,{...claim,bookingId:'active'},'resident'),/expired/i);
  await f.invoke(request,claim,'resident');
  await assert.rejects(f.invoke(request,{...claim,amountMinor:1},'resident'),/already exists/i);
  await assert.rejects(f.invoke(reject,{bookingId:'booking',reason:'Invalid'},'other'),/authorized active Admin/i);
  await assert.rejects(f.invoke(status,{bookingId:'booking'},'other'),/access denied/i);
  await f.invoke(reject,{bookingId:'booking',reason:'No bank credit'});
  const view=(await f.invoke(status,{bookingId:'booking'},'resident')).request;
  assert.equal(view.status,'rejected');
  assert.equal(view.rejectionReason,'No bank credit');
  assert.equal([...f.store.keys()].filter(p=>p.startsWith('facilityUnreportedReceipts/')).length,0);
});

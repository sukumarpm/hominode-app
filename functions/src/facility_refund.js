const {createHash} = require('node:crypto');
const {RegistrationError} = require('./register_resident');
const {requireOperationalAdmin} = require('./resident_identity');
const {buildAuditLog} = require('./audit_log');
const ledger = require('./billing_v2_ledger');
const {historyFor, liability, verifyProjection, normalizedReference} = require('./payment_v2');
const {trustedNow} = require('./facility_reservation');
const hash = value => createHash('sha256').update(JSON.stringify(value)).digest('hex');
const fail = (message, code='failed-precondition') => {throw new RegistrationError(code,message);};
function identifier(value) {
  if(typeof value!=='string'||!value||value!==value.trim()||value.length>128||/[\/\u0000-\u001f\u007f]/.test(value)||['.','..'].includes(value)) fail('Invalid refund identifier.','invalid-argument');
  return value;
}
function signedTotal(values) {
  const total=values.reduce((sum,value)=>{if(!Number.isSafeInteger(value))fail('Invalid financial amount.');return sum+BigInt(value);},0n);
  if(total>BigInt(Number.MAX_SAFE_INTEGER)||total<BigInt(Number.MIN_SAFE_INTEGER))fail('Financial total overflow.');
  return Number(total);
}
function validateRefund(value,id,communityId) {
  if(value?.id!==id||value.schemaVersion!==1||value.communityId!==communityId||value.currency!=='INR'||
    value.fundingSource!=='community'||value.communityFundsConfirmed!==true||value.payoutCompleted!==true||
    !Number.isSafeInteger(value.amountMinor)||value.amountMinor<=0||!Number.isSafeInteger(value.payoutAtMs)||value.payoutAtMs<0||
    !['cash','bank_transfer','upi'].includes(value.payoutMethod)||typeof value.payoutReference!=='string'||!value.payoutReference||
    typeof value.reason!=='string'||!value.reason.trim()||value.reason.length>500||
    !Number.isSafeInteger(value.recordedAtMs)||value.recordedAtMs<value.payoutAtMs) fail('Invalid facility refund history.');
  for(const field of ['bookingId','billId','transactionId','settlementId','residentId','recordedBy'])identifier(value[field]);
  return value;
}
async function readFacilityRefunds(db,communityId,residentId) {
  let query=db.collection('facilityRefundTransactions').where('communityId','==',communityId);
  if(residentId)query=query.where('residentId','==',residentId);
  const snapshot=await query.limit(20001).get();
  const rows=snapshot.docs.filter(doc=>doc.ref.path===`facilityRefundTransactions/${doc.id}`);
  if(rows.length>20000)fail('Facility refund history limit exceeded.');
  return rows.map(doc=>{const value=validateRefund(doc.data(),doc.id,communityId);
    if(residentId&&value.residentId!==residentId)fail('Refund resident scope mismatch.');return value;});
}
function refundActivity(refunds,grossReceivedMinor,receiptScope='billing_v2') {
  const totalMinor=signedTotal(refunds.map(r=>r.amountMinor));
  const methods=Object.fromEntries(['cash','bank_transfer','upi'].map(method=>[method,{
    count:refunds.filter(r=>r.payoutMethod===method).length,
    totalMinor:signedTotal(refunds.filter(r=>r.payoutMethod===method).map(r=>r.amountMinor))}]));
  return {receiptScope,grossReceivedMinor,facilityRefundsMinor:totalMinor,netCollectionsMinor:signedTotal([grossReceivedMinor,-totalMinor]),
    refundCount:refunds.length,methods,refunds,
    accountingBasis:'gross_receipts_less_external_facility_refunds_not_bank_balance'};
}
async function recordFacilityRefundCore({db,auth,data,now=Date.now}, cancellation=false) {
  const allowed=['bookingId','transactionId','amountMinor','reason','payoutMethod','payoutAtMs','payoutReference',
    'fundingSource','communityFundsConfirmed','payoutCompleted','idempotencyKey','proofAssetId'];
  if(!data||typeof data!=='object'||Array.isArray(data)||Object.keys(data).some(k=>!allowed.includes(k)))fail('Unexpected refund fields.','invalid-argument');
  const bookingId=identifier(data.bookingId),transactionId=identifier(data.transactionId),key=identifier(data.idempotencyKey);
  const reason=typeof data.reason==='string'?data.reason.trim():'';
  const reference=normalizedReference(data.payoutReference);
  if(!Number.isSafeInteger(data.amountMinor)||data.amountMinor<=0||!reason||reason.length>500||
    !['cash','bank_transfer','upi'].includes(data.payoutMethod)||!Number.isSafeInteger(data.payoutAtMs)||data.payoutAtMs<0||
    !reference||reference.length>200||data.fundingSource!=='community'||data.communityFundsConfirmed!==true||data.payoutCompleted!==true) {
    fail('Record only an exceptional refund already paid from community funds. Amount, reason, payout date and reference (cash voucher for cash) are required.','invalid-argument');
  }
  return db.runTransaction(async tx=>{
    const nowMs=trustedNow(now);
    if(data.payoutAtMs>nowMs)fail('Actual payout date cannot be in the future.','invalid-argument');
    const booking=(await tx.get(db.collection('bookings').doc(bookingId))).data();
    if(!booking)fail('Booking not found.','not-found');
    const communityId=identifier(booking.communityId);
    const actor=await requireOperationalAdmin(db,auth,communityId,tx);
    if(booking.facilityFinancialVersion!==1||booking.paymentStatus!=='paid'||booking.facilityTransactionId!==transactionId)fail('Only verified facility receipts can be refunded.');
    if(cancellation && !['pending','confirmed','approved','cancelled','expired'].includes(booking.status))fail('Booking cannot be cancelled.');
    if(data.proofAssetId){const asset=(await tx.get(db.collection('storageImageUploads').doc(identifier(data.proofAssetId)))).data();if(asset?.state!=='ready'||asset.feature!=='facility_refund'||asset.resourceId!==bookingId||asset.ownerId!==actor.uid||asset.communityId!==communityId)fail('Invalid private refund proof.','permission-denied');}
    const cancel=()=>{if(cancellation)tx.update(db.collection('bookings').doc(bookingId),{status:booking.status==='expired'?'expired':'cancelled',cancellationStatus:'confirmed',cancellationReason:booking.cancellationReason||data.reason,cancelledBy:actor.uid,cancelledAtMs:nowMs});};
    const scope={communityId,residentId:identifier(booking.userId),currency:'INR'};
    const billId=identifier(booking.facilityBillId),settlementId=identifier(booking.facilitySettlementId);
    const transaction=(await tx.get(db.collection('paymentTransactions').doc(transactionId))).data();
    const settlement=(await tx.get(db.collection('paymentSettlementsV2').doc(settlementId))).data();
    if(!transaction||!settlement||settlement.transaction?.id!==transactionId||transaction.sourceId!==settlementId||
      transaction.communityId!==communityId||transaction.residentId!==scope.residentId||
      settlement.facilityVerification?.bookingId!==bookingId||settlement.facilityVerification?.billId!==billId||
      settlement.facilityVerification?.paymentReceived!==true||settlement.facilityVerification?.verifiedBy!==settlement.createdBy||
      transaction.amountMinor!==booking.amountMinor||data.payoutAtMs<transaction.receivedAt)fail('Original facility settlement requires reconciliation.');
    ledger.assertImmutableRetry(transaction,settlement.transaction);
    if(settlement.allocationEvents?.length!==1||settlement.allocationEvents[0].billId!==billId||
      settlement.allocationEvents[0].amountMinor!==transaction.amountMinor||settlement.creditEntries?.length!==0)fail('Original allocation requires reconciliation.');
    const history=await historyFor(db,tx,scope);
    const billSnap=await tx.get(db.collection('bills').doc(billId));
    const checked=await verifyProjection(db,tx,await liability(db,tx,billSnap,scope),scope,history,nowMs);
    if(checked.bill.status!=='paid'||checked.bill.paidAmountMinor!==transaction.amountMinor||checked.bill.creditAppliedMinor!==0||checked.outstandingAmountMinor!==0||
      history.payments.remainingAllocations.filter(a=>a.transactionId===transactionId&&a.billId===billId).reduce((sum,a)=>sum+a.remainingAmountMinor,0)!==transaction.amountMinor)fail('Original receipt is not fully allocated to this facility.');
    const savedAllocation=history.paymentAllocations.find(a=>a.id===settlement.allocationEvents[0].id);
    if(!savedAllocation)fail('Original allocation is missing.');ledger.assertImmutableRetry(savedAllocation,settlement.allocationEvents[0]);
    const request={bookingId,transactionId,communityId,residentId:scope.residentId,billId,settlementId,amountMinor:data.amountMinor,
      ...(data.proofAssetId?{proofAssetId:data.proofAssetId}:{}),reason,payoutMethod:data.payoutMethod,payoutAtMs:data.payoutAtMs,payoutReference:reference,fundingSource:'community',communityFundsConfirmed:true,payoutCompleted:true};
    const requestHash=hash(request),refundId=`facility_refund_${hash([communityId,key])}`;
    const ref=db.collection('facilityRefundTransactions').doc(refundId);
    const guardRef=db.collection('facilityRefundPayoutGuards').doc(hash([communityId,data.payoutMethod==='cash'?'cash':'bank',reference]));
    const existing=(await tx.get(ref)).data(),guard=(await tx.get(guardRef)).data();
    const retry=async saved=>{
      validateRefund(saved,saved.id,communityId);
      if(saved.requestHash!==requestHash||Object.keys(request).some(k=>saved[k]!==request[k]))fail('Refund idempotency conflict.','already-exists');
      if(!(await tx.get(db.collection('auditLogs').doc(saved.id))).exists)fail('Refund audit history requires reconciliation.');
      cancel();return {success:true,refundId:saved.id,bookingId,billId,transactionId,amountMinor:saved.amountMinor,alreadyRecorded:true};
    };
    if(existing){if(guard?.refundId!==existing.id||guard?.requestHash!==existing.requestHash)fail('Refund payout guard requires reconciliation.');return retry(existing);}
    if(guard){const saved=(await tx.get(db.collection('facilityRefundTransactions').doc(guard.refundId))).data();if(!saved)fail('Refund payout guard requires reconciliation.');return retry(saved);}
    const accountRef=db.collection('facilityRefundAccounts').doc(transactionId);
    const account=(await tx.get(accountRef)).data();
    const snapshot=await tx.get(db.collection('facilityRefundTransactions').where('communityId','==',communityId).where('transactionId','==',transactionId).limit(2001));
    if(snapshot.docs.length>2000)fail('Refund history requires reconciliation.');
    const historyRefunds=snapshot.docs.map(doc=>validateRefund(doc.data(),doc.id,communityId));
    if(historyRefunds.some(r=>r.bookingId!==bookingId||r.residentId!==scope.residentId||r.billId!==billId))fail('Refund history scope mismatch.');
    const refunded=signedTotal(historyRefunds.map(r=>r.amountMinor));
    if((!account&&refunded!==0)||(account&&(account.communityId!==communityId||account.transactionId!==transactionId||account.refundedMinor!==refunded)))fail('Refund account requires reconciliation.');
    const total=signedTotal([refunded,data.amountMinor]);
    if(total>transaction.amountMinor)fail('Cumulative refunds cannot exceed the original collected amount.','invalid-argument');
    const value={schemaVersion:1,id:refundId,...request,currency:'INR',requestHash,receiptId:`HOMINODE-V2-${transactionId}`,recordedBy:actor.uid,recordedAtMs:nowMs};
    const audit=buildAuditLog({actorUid:actor.uid,actorRole:'admin',communityId,action:'facility.refund.record',targetType:'facilityRefundTransaction',targetId:refundId,
      summary:'Exceptional facility refund recorded after external community-funded payout',metadata:{cancellationConfirmed:cancellation,bookingId,billId,transactionId,amountMinor:data.amountMinor,payoutMethod:data.payoutMethod,payoutAtMs:data.payoutAtMs,fundingSource:'community'}});
    cancel();tx.create(ref,value);tx.create(guardRef,{communityId,refundId,requestHash});
    tx.set(accountRef,{communityId,residentId:scope.residentId,transactionId,refundedMinor:total,version:(account?.version||0)+1});
    tx.create(db.collection('auditLogs').doc(refundId),audit);
    return {success:true,refundId,bookingId,billId,transactionId,amountMinor:data.amountMinor,alreadyRecorded:false};
  });
}
async function confirmFacilityCancellationCore(args){
 const data=args.data;if(!data||Object.keys(data).some(k=>!['bookingId','reason','refund'].includes(k)))fail('Unexpected cancellation fields.','invalid-argument');
 if(data.refund){if(typeof data.refund!=='object'||Array.isArray(data.refund))fail('Invalid refund.','invalid-argument');return recordFacilityRefundCore({...args,data:{...data.refund,bookingId:data.bookingId}},true);}
 return require('./facility_payment').cancelAdminAmenityBookingCore({...args,data:{bookingId:data.bookingId,reason:data.reason}});
}
module.exports={confirmFacilityCancellationCore,recordFacilityRefundCore,readFacilityRefunds,refundActivity,signedTotal};

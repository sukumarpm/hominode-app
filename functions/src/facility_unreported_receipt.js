const {createHash} = require('node:crypto');
const {Timestamp} = require('firebase-admin/firestore');
const {RegistrationError} = require('./register_resident');
const {requireOperationalAdmin} = require('./resident_identity');
const {buildAuditLog} = require('./audit_log');
const {normalizedReference} = require('./payment_v2');
const {id, fields} = require('./facility_payment');
const reservation = require('./facility_reservation');
const {signedTotal} = require('./facility_refund');
const hash = value => createHash('sha256').update(JSON.stringify(value)).digest('hex');
const fail = (message, code='failed-precondition') => { throw new RegistrationError(code,message); };
const methods = ['cash','upi','bank_transfer'];
const collection = 'facilityUnreportedReceipts';
function reference(value) {
  const ref = normalizedReference(value);
  if (!ref || ref.length > 200) fail('An actual transaction reference or cash voucher is required.','invalid-argument');
  return ref;
}
function amount(value) {
  if (!Number.isSafeInteger(value) || value <= 0) fail('Invalid amount.','invalid-argument');
  return value;
}
function date(value, nowMs) {
  if (!Number.isSafeInteger(value) || value < 0 || value > nowMs) fail('Invalid actual transaction time.','invalid-argument');
  return value;
}
function reason(value) {
  if (typeof value !== 'string' || !value.trim() || value.trim().length > 500) fail('A reason is required.','invalid-argument');
  return value.trim();
}
function method(value) {
  if (!methods.includes(value)) fail('Invalid payment method.','invalid-argument');
  return value;
}
async function recordUnreportedFacilityReceiptCore({db,auth,data,now=Date.now}) {
  fields(data,['bookingId','amountMinor','paymentMethod','paymentReference','receivedAtMs','paymentReceived','reason']);
  const bookingId=id(data.bookingId), nowMs=reservation.trustedNow(now);
  if(data.paymentReceived!==true) fail('Confirm actual receipt of money.','invalid-argument');
  const details={amountMinor:amount(data.amountMinor),paymentMethod:method(data.paymentMethod),
    paymentReference:reference(data.paymentReference),receivedAtMs:date(data.receivedAtMs,nowMs),reason:reason(data.reason)};
  return db.runTransaction(async tx=>{
    const booking=(await tx.get(db.collection('bookings').doc(bookingId))).data();
    if(!booking) fail('Booking not found.','not-found');
    const communityId=id(booking.communityId), residentId=id(booking.userId);
    const actor=await requireOperationalAdmin(db,auth,communityId,tx);
    if(!reservation.managed(booking) || !(booking.status==='expired' || (booking.status==='pending' && reservation.expired(booking,nowMs))) ||
      booking.paymentStatus==='paid' || booking.facilityBillId || booking.facilitySettlementId || booking.facilityTransactionId)
      fail('Only expired, unsettled paid reservations qualify.');
    const request={communityId,residentId,bookingId,...details};
    const requestHash=hash(request), receiptId='facility_unreported_'+hash([communityId,details.paymentMethod==='cash'?'cash':'bank',details.paymentReference]);
    const ref=db.collection(collection).doc(receiptId);
    const existing=(await tx.get(ref)).data();
    if(existing){
      if(existing.requestHash!==requestHash) fail('Receipt reference already recorded.','already-exists');
      return {success:true,receiptId,alreadyRecorded:true};
    }
    const residentGuard=db.collection('paymentReferenceGuardsV2').doc('payment_reference_v2_'+hash([communityId,residentId,details.paymentReference]));
    const bankGuard=db.collection('communityBankCreditGuardsV2').doc('bank_credit_v2_'+hash([communityId,details.paymentReference]));
    if((await tx.get(residentGuard)).exists || (details.paymentMethod!=='cash' && (await tx.get(bankGuard)).exists))
      fail('Payment reference already recorded.','already-exists');
    const historic=await tx.get(db.collection('paymentTransactions').where('communityId','==',communityId).limit(20001));
    if(historic.docs.length>20000) fail('Payment history requires reconciliation.');
    if(historic.docs.some(doc=>normalizedReference(doc.data().reference)===details.paymentReference))
      fail('Payment reference already recorded.','already-exists');
    const value={schemaVersion:1,id:receiptId,...request,requestHash,currency:'INR',recordedBy:actor.uid,recordedAtMs:nowMs};
    tx.create(ref,value);
    tx.create(residentGuard,{schemaVersion:2,communityId,residentId,referenceHash:hash(details.paymentReference),reconciliationReceiptId:receiptId,createdAt:Timestamp.fromMillis(nowMs)});
    if(details.paymentMethod!=='cash') tx.create(bankGuard,{schemaVersion:2,communityId,bankCreditReference:details.paymentReference,reconciliationReceiptId:receiptId,createdBy:actor.uid,createdAt:Timestamp.fromMillis(nowMs)});
    tx.create(db.collection('auditLogs').doc(receiptId),buildAuditLog({actorUid:actor.uid,actorRole:'admin',communityId,action:'facility.unreported.receipt',targetType:collection,targetId:receiptId,summary:'Actual receipt recorded as refundable liability',metadata:{bookingId,amountMinor:details.amountMinor}}));
    return {success:true,receiptId,alreadyRecorded:false};
  });
}
async function confirmUnreportedFacilityRefundCore({db,auth,data,now=Date.now}) {
  fields(data,['receiptId','payoutMethod','payoutReference','payoutAtMs','payoutCompleted','reason']);
  const receiptId=id(data.receiptId),nowMs=reservation.trustedNow(now);
  if(data.payoutCompleted!==true) fail('Confirm actual completed refund.','invalid-argument');
  const details={payoutMethod:method(data.payoutMethod),payoutReference:reference(data.payoutReference),payoutAtMs:date(data.payoutAtMs,nowMs),reason:reason(data.reason)};
  return db.runTransaction(async tx=>{
    const ref=db.collection(collection).doc(receiptId),receipt=(await tx.get(ref)).data();
    if(!receipt) fail('Receipt not found.','not-found');
    const actor=await requireOperationalAdmin(db,auth,id(receipt.communityId),tx);
    if(details.payoutAtMs<receipt.receivedAtMs) fail('Refund cannot predate receipt.','invalid-argument');
    const requestHash=hash(details);
    if(receipt.refund){
      if(receipt.refund.requestHash!==requestHash) fail('Receipt already refunded.','already-exists');
      return {success:true,receiptId,alreadyRecorded:true};
    }
    const guardRef=db.collection('facilityRefundPayoutGuards').doc(hash([receipt.communityId,details.payoutMethod==='cash'?'cash':'bank',details.payoutReference]));
    if((await tx.get(guardRef)).exists) fail('Refund reference already recorded.','already-exists');
    const refund={...details,amountMinor:amount(receipt.amountMinor),requestHash,recordedBy:actor.uid,recordedAtMs:nowMs};
    tx.update(ref,{refund});
    tx.create(guardRef,{communityId:receipt.communityId,reconciliationReceiptId:receiptId,requestHash});
    tx.create(db.collection('auditLogs').doc('refund_'+receiptId),buildAuditLog({actorUid:actor.uid,actorRole:'admin',communityId:receipt.communityId,action:'facility.unreported.refund',targetType:collection,targetId:receiptId,summary:'Full external refund confirmed',metadata:{amountMinor:refund.amountMinor}}));
    return {success:true,receiptId,alreadyRecorded:false};
  });
}
async function listUnreportedFacilityReceiptsCore({db,auth,data}) {
  fields(data,['communityId']);
  const communityId=id(data.communityId);
  await requireOperationalAdmin(db,auth,communityId);
  return {success:true,receipts:await readUnreportedReceipts(db,communityId)};
}
async function readUnreportedReceipts(db,communityId) {
  const snapshot=await db.collection(collection).where('communityId','==',communityId).limit(20001).get();
  if(snapshot.docs.length>20000) fail('Reconciliation history limit exceeded.');
  return snapshot.docs.map(doc=>{
    const r=doc.data();
    if(r.id!==doc.id || r.communityId!==communityId || r.currency!=='INR' || r.schemaVersion!==1 ||
      !Number.isSafeInteger(r.amountMinor) || r.amountMinor<=0 || !Number.isSafeInteger(r.receivedAtMs) ||
      (r.refund && (r.refund.amountMinor!==r.amountMinor || !Number.isSafeInteger(r.refund.payoutAtMs) || r.refund.payoutAtMs<r.receivedAtMs)))
      fail('Invalid reconciliation history.');
    return r;
  });
}
function reconciliationActivity(receipts,periodOf,period) {
  const incoming=receipts.filter(r=>periodOf(r.receivedAtMs)===period);
  const outgoing=receipts.filter(r=>r.refund && periodOf(r.refund.payoutAtMs)===period);
  const receivedMinor=signedTotal(incoming.map(r=>r.amountMinor));
  const refundedMinor=signedTotal(outgoing.map(r=>r.refund.amountMinor));
  const outstandingRefundableMinor=signedTotal(receipts.filter(r=>periodOf(r.receivedAtMs)<=period && (!r.refund || periodOf(r.refund.payoutAtMs)>period)).map(r=>r.amountMinor));
  return {receivedMinor,refundedMinor,netMovementMinor:signedTotal([receivedMinor,-refundedMinor]),outstandingRefundableMinor,receiptCount:incoming.length,refundCount:outgoing.length};
}
module.exports={recordUnreportedFacilityReceiptCore,confirmUnreportedFacilityRefundCore,listUnreportedFacilityReceiptsCore,readUnreportedReceipts,reconciliationActivity};

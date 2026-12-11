const {createHash} = require('node:crypto');
const {Timestamp} = require('firebase-admin/firestore');
const {RegistrationError,verifiedPhoneAuth} = require('./register_resident');
const {requireOperationalAdmin} = require('./resident_identity');
const {buildAuditLog} = require('./audit_log');
const {normalizedReference} = require('./payment_v2');
const {id, fields} = require('./facility_payment');
const reservation = require('./facility_reservation');
const {signedTotal} = require('./facility_refund');
const {createPaymentNotificationWrites}=require('./payment_v2_notifications');
const hash = value => createHash('sha256').update(JSON.stringify(value)).digest('hex');
const fail = (message, code='failed-precondition') => { throw new RegistrationError(code,message); };
const methods = ['cash','upi','bank_transfer'];
const collection = 'facilityUnreportedReceipts';
const requests = 'facilityExpiredRefundRequests';
function eligible(booking,nowMs) {
  return reservation.managed(booking) && Number.isSafeInteger(booking.amountMinor) && booking.amountMinor>0 && (booking.status==='expired'||(booking.status==='pending'&&reservation.expired(booking,nowMs))) && booking.paymentStatus!=='paid' && !booking.facilityBillId && !booking.facilitySettlementId && !booking.facilityTransactionId;
}
function receiptIdFor(communityId,paymentMethod,paymentReference) {
  return 'facility_unreported_'+hash([communityId,paymentMethod==='cash'?'cash':'bank',paymentReference]);
}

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
    if(!eligible(booking,nowMs))
      fail('Only expired, unsettled paid reservations qualify.');
    const request={communityId,residentId,bookingId,...details};
    const requestHash=hash(request), receiptId=receiptIdFor(communityId,details.paymentMethod,details.paymentReference);
    const claimRef=db.collection(requests).doc(bookingId),claim=(await tx.get(claimRef)).data();
    const matchesClaim=claim && claim.status==='awaiting_verification' && claim.communityId===communityId && claim.residentId===residentId && claim.paymentReference===details.paymentReference && claim.paymentMethod===details.paymentMethod;
    const linkClaim=()=>{if(matchesClaim){tx.update(claimRef,{status:'verified',receiptId,verifiedAtMs:nowMs,verifiedBy:actor.uid});createPaymentNotificationWrites(tx,db,'expired_facility_refund_verified',bookingId,{communityId,recipientUid:residentId},nowMs);}};
    const ref=db.collection(collection).doc(receiptId);
    const existing=(await tx.get(ref)).data();
    if(existing){
      if(existing.requestHash!==requestHash) fail('Receipt reference already recorded.','already-exists');
      linkClaim();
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
    linkClaim();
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
    createPaymentNotificationWrites(tx,db,'expired_facility_refund_completed',receiptId,{communityId:receipt.communityId,recipientUid:receipt.residentId},nowMs);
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
async function requestExpiredFacilityRefundCore({db,auth,data,now=Date.now}) {
  fields(data,['bookingId','amountMinor','paymentMethod','paymentReference','paidAtMs','proofAssetId']);
  const bookingId=id(data.bookingId),nowMs=reservation.trustedNow(now);
  const {uid}=verifiedPhoneAuth(auth);
  const claim={amountMinor:amount(data.amountMinor),paymentMethod:method(data.paymentMethod),
    paymentReference:reference(data.paymentReference),paidAtMs:date(data.paidAtMs,nowMs),
    proofAssetId:data.proofAssetId?id(data.proofAssetId):null};
  return db.runTransaction(async tx=>{
    const {resident}=await require('./amenity_booking').requireOperationalResident(db,auth,tx);
    const booking=(await tx.get(db.collection('bookings').doc(bookingId))).data();
    if(!booking||booking.userId!==uid||booking.communityId!==resident.communityId)fail('Booking access denied.','permission-denied');
    if(!eligible(booking,nowMs))fail('Only expired, unsettled paid reservations qualify.');
    const ref=db.collection(requests).doc(bookingId),existing=(await tx.get(ref)).data();
    const requestHash=hash(claim);
    if(existing){
      if(existing.residentId!==uid||existing.communityId!==booking.communityId)fail('Request access denied.','permission-denied');
      if(existing.requestHash===requestHash)return {success:true,bookingId,alreadyRequested:true};
      fail('A refund request already exists. Contact Community Admin.','already-exists');
    }
    if(claim.proofAssetId){
      const asset=(await tx.get(db.collection('storageImageUploads').doc(claim.proofAssetId))).data();
      if(asset?.state!=='ready'||asset.feature!=='facility_payment'||asset.resourceId!==bookingId||asset.ownerId!==uid||asset.communityId!==booking.communityId)fail('Invalid private payment proof.','permission-denied');
    }
    const receiptId=receiptIdFor(booking.communityId,claim.paymentMethod,claim.paymentReference);
    const receipt=(await tx.get(db.collection(collection).doc(receiptId))).data();
    const linked=receipt && receipt.bookingId===bookingId && receipt.residentId===uid && receipt.communityId===booking.communityId;
    const value={schemaVersion:1,bookingId,communityId:booking.communityId,residentId:uid,...claim,requestHash,
      status:linked?'verified':'awaiting_verification',createdAtMs:nowMs,...(linked?{receiptId}: {})};
    const admins=linked?[]:(await tx.get(db.collection('admins').where('authorizedCommunityIds','array-contains',booking.communityId))).docs.filter(d=>d.data()?.uid===d.id&&d.data()?.role==='admin'&&d.data()?.isActive===true);
    tx.create(ref,value);
    for(const admin of admins)createPaymentNotificationWrites(tx,db,'expired_facility_refund_requested',hash([bookingId,admin.id]),{communityId:booking.communityId,recipientUid:admin.id},nowMs);
    tx.create(db.collection('auditLogs').doc('expired_refund_request_'+bookingId),buildAuditLog({actorUid:uid,actorRole:'resident',communityId:booking.communityId,action:'facility.expired.refund.request',targetType:requests,targetId:bookingId,summary:'Resident requested refund for expired reservation',metadata:{bookingId}}));
    return {success:true,bookingId,alreadyRequested:false};
  });
}
async function rejectExpiredFacilityRefundCore({db,auth,data,now=Date.now}) {
  fields(data,['bookingId','reason']);
  const bookingId=id(data.bookingId),why=reason(data.reason),nowMs=reservation.trustedNow(now);
  return db.runTransaction(async tx=>{
    const ref=db.collection(requests).doc(bookingId),claim=(await tx.get(ref)).data();
    if(!claim)fail('Refund request not found.','not-found');
    const actor=await requireOperationalAdmin(db,auth,id(claim.communityId),tx);
    if(claim.status==='rejected'&&claim.rejectionReason===why)return {success:true,alreadyRejected:true};
    if(claim.status!=='awaiting_verification')fail('Only pending requests can be rejected.');
    tx.update(ref,{status:'rejected',rejectionReason:why,rejectedAtMs:nowMs,rejectedBy:actor.uid});
    createPaymentNotificationWrites(tx,db,'expired_facility_refund_rejected',bookingId,{communityId:claim.communityId,recipientUid:claim.residentId},nowMs);
    tx.create(db.collection('auditLogs').doc('expired_refund_reject_'+bookingId),buildAuditLog({actorUid:actor.uid,actorRole:'admin',communityId:claim.communityId,action:'facility.expired.refund.reject',targetType:requests,targetId:bookingId,summary:'Expired reservation refund request rejected',metadata:{reason:why}}));
    return {success:true,alreadyRejected:false};
  });
}
async function refundRequestView(db,claim){
  if(!claim)return null;
  const receipt=claim.receiptId?(await db.collection(collection).doc(claim.receiptId).get()).data():null;
  if(claim.receiptId&&(!receipt||receipt.communityId!==claim.communityId||receipt.residentId!==claim.residentId||receipt.bookingId!==claim.bookingId))fail('Refund request requires reconciliation.');
  const {requestHash,verifiedBy,rejectedBy,...view}=claim;
  return {...view,status:receipt?(receipt.refund?'refunded':'refund_pending'):claim.status,
    ...(receipt?{verifiedAmountMinor:receipt.amountMinor}:{}),
    ...(receipt?.refund?{refund:{amountMinor:receipt.refund.amountMinor,payoutAtMs:receipt.refund.payoutAtMs,payoutReference:receipt.refund.payoutReference,payoutMethod:receipt.refund.payoutMethod}}:{})};
}
async function getExpiredFacilityRefundCore({db,auth,data}){
  fields(data,['bookingId']);
  const bookingId=id(data.bookingId),{uid}=verifiedPhoneAuth(auth);
  const booking=(await db.collection('bookings').doc(bookingId).get()).data();
  const user=(await db.collection('users').doc(uid).get()).data();
  if(!booking||booking.userId!==uid||user?.uid!==uid||user.role!=='resident'||user.communityId!==booking.communityId)fail('Booking access denied.','permission-denied');
  const claim=(await db.collection(requests).doc(bookingId).get()).data();
  if(claim&&(claim.residentId!==uid||claim.communityId!==booking.communityId))fail('Request access denied.','permission-denied');
  return {success:true,request:await refundRequestView(db,claim)};
}
async function listExpiredFacilityRefundsCore({db,auth,data}){
  fields(data,['communityId']);
  const communityId=id(data.communityId);
  await requireOperationalAdmin(db,auth,communityId);
  const snap=await db.collection(requests).where('communityId','==',communityId).limit(20001).get();
  if(snap.docs.length>20000)fail('Refund request history limit exceeded.');
  return {success:true,requests:await Promise.all(snap.docs.map(doc=>refundRequestView(db,doc.data())))};
}
module.exports={recordUnreportedFacilityReceiptCore,confirmUnreportedFacilityRefundCore,listUnreportedFacilityReceiptsCore,readUnreportedReceipts,reconciliationActivity,requestExpiredFacilityRefundCore,rejectExpiredFacilityRefundCore,getExpiredFacilityRefundCore,listExpiredFacilityRefundsCore};

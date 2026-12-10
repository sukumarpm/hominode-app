const {createHash}=require('node:crypto');
const {FieldValue}=require('firebase-admin/firestore');
const {RegistrationError,verifiedPhoneAuth}=require('./register_resident');
const {requireOperationalAdmin}=require('./resident_identity');
const {buildAuditLog}=require('./audit_log');
const {id,fields}=require('./facility_payment');
const reservation=require('./facility_reservation');
const fail=(message,code='failed-precondition')=>{throw new RegistrationError(code,message);};
const referenceFor=(communityId,bookingId)=>`F-${createHash('sha256').update(JSON.stringify([communityId,bookingId])).digest('hex').slice(0,20).toUpperCase()}`;
async function owner(db,tx,auth,bookingId){
 const {uid}=verifiedPhoneAuth(auth),snap=await tx.get(db.collection('bookings').doc(bookingId)),booking=snap.data();
 const user=(await tx.get(db.collection('users').doc(uid))).data();
 if(!booking)fail('Booking not found.','not-found');
 if(user?.uid!==uid||user.role!=='resident'||user.communityId!==booking.communityId||booking.userId!==uid)fail('Booking access denied.','permission-denied');
 if(!reservation.managed(booking)||!Number.isSafeInteger(booking.amountMinor)||booking.amountMinor<=0)fail('A managed paid reservation is required.');
 return booking;
}
async function prepareFacilityPaymentCore({db,auth,data,now=Date.now}){
 fields(data,['bookingId']);const bookingId=id(data.bookingId);
 return db.runTransaction(async tx=>{
  await require('./amenity_booking').requireOperationalResident(db,auth,tx);
  const booking=await owner(db,tx,auth,bookingId);
  if(booking.status!=='pending'||booking.paymentStatus!=='awaiting_payment'||booking.paymentReport||booking.cancellationStatus==='requested'||reservation.expired(booking,reservation.trustedNow(now)))fail('Reservation is no longer eligible for payment.');
  const config=(await tx.get(db.collection('communityPaymentConfigs').doc(booking.communityId))).data()?.directUpi;
  if(config?.enabled!==true||typeof config.vpa!=='string'||typeof config.payeeName!=='string')fail('Contact Community Admin for payment instructions.');
  const paymentReference=referenceFor(booking.communityId,bookingId);
  const guardRef=db.collection('facilityPaymentReferences').doc(paymentReference),guard=(await tx.get(guardRef)).data();
  if(guard&&(guard.bookingId!==bookingId||guard.communityId!==booking.communityId))fail('Payment reference conflict.');
  if(reservation.expired(booking,reservation.trustedNow(now)))fail('Reservation expired. Make a new booking.');
  if(!guard)tx.create(guardRef,{bookingId,communityId:booking.communityId});
  const amount=`${Math.floor(booking.amountMinor/100)}.${String(booking.amountMinor%100).padStart(2,'0')}`;
  const params=new URLSearchParams({pa:config.vpa,pn:config.payeeName,am:amount,cu:'INR',tr:paymentReference,tn:`Facility ${paymentReference}`});
  return {bookingId,communityId:booking.communityId,residentId:booking.userId,amountMinor:booking.amountMinor,vpa:config.vpa,payeeName:config.payeeName,paymentReference,paymentUri:`upi://pay?${params}`,reservationExpiresAtMs:reservation.expiresAt(booking)};
 });
}
async function reportFacilityPaymentCore({db,auth,data,now=Date.now}){
 fields(data,['bookingId','transactionReference','proofAssetId','paymentMethod']);const bookingId=id(data.bookingId);
 const paymentMethod=data.paymentMethod||'upi';if(!['upi','bank_transfer','cash'].includes(paymentMethod))fail('Invalid payment method.','invalid-argument');
 const reference=typeof data.transactionReference==='string'?data.transactionReference.trim():'';
 if(!reference||reference.length>200)fail('A transaction reference or cash voucher is required.','invalid-argument');
 return db.runTransaction(async tx=>{
  const booking=await owner(db,tx,auth,bookingId),nowMs=reservation.trustedNow(now);
  if(booking.status!=='pending'||reservation.expired(booking,nowMs))fail('Reservation expired or closed. Make a new booking. If you transferred money, contact Community Admin.');
  if(booking.paymentReport){
   if(booking.paymentReport.paymentMethod!==paymentMethod||booking.paymentReport.transactionReference!==reference||booking.paymentReport.proofAssetId!==(data.proofAssetId||null))fail('A payment has already been reported. Contact Community Admin.','already-exists');
   return {bookingId,paymentStatus:booking.paymentStatus,retainsReservation:booking.status==='pending'&&booking.paymentStatus==='payment_reported'&&!reservation.expired(booking,nowMs),alreadyReported:true};
  }
  if(booking.paymentStatus!=='awaiting_payment'||booking.cancellationStatus==='requested')fail('Reservation is no longer eligible for payment reporting.');
  if(data.proofAssetId){
   const asset=(await tx.get(db.collection('storageImageUploads').doc(id(data.proofAssetId)))).data();
   if(asset?.state!=='ready'||asset.feature!=='facility_payment'||asset.resourceId!==bookingId||asset.ownerId!==auth.uid||asset.communityId!==booking.communityId)fail('Invalid private payment proof.','permission-denied');
  }
  if(reservation.expired(booking,reservation.trustedNow(now)))fail('Reservation expired. Make a new booking. If you transferred money, contact Community Admin.');
  const retainsReservation=true;
  const report={paymentMethod,status:'reported',reportedAtMs:nowMs,transactionReference:reference,proofAssetId:data.proofAssetId||null,retainsReservation,paymentReference:referenceFor(booking.communityId,bookingId)};
  tx.update(db.collection('bookings').doc(bookingId),{paymentReport:report,paymentStatus:'payment_reported',updatedAt:FieldValue.serverTimestamp()});
  tx.create(db.collection('auditLogs').doc(`facility_report_${bookingId}`),buildAuditLog({actorUid:auth.uid,actorRole:'resident',communityId:booking.communityId,action:'facility.payment.report',targetType:'booking',targetId:bookingId,summary:'Resident reported payment; verification required',metadata:{retainsReservation,transactionReference:reference}}));
  return {bookingId,paymentStatus:'payment_reported',retainsReservation,alreadyReported:false};
 });
}
async function rejectFacilityPaymentReportCore({db,auth,data,now=Date.now}){
 fields(data,['bookingId','reason']);const bookingId=id(data.bookingId),reason=typeof data.reason==='string'?data.reason.trim():'';
 if(!reason||reason.length>500)fail('A rejection reason is required.','invalid-argument');
 return db.runTransaction(async tx=>{
  const ref=db.collection('bookings').doc(bookingId),booking=(await tx.get(ref)).data();if(!booking)fail('Booking not found.','not-found');
  const actor=await requireOperationalAdmin(db,auth,id(booking.communityId),tx);
  if(booking.paymentStatus==='paid')fail('A verified receipt cannot be rejected.');
  if(booking.paymentReport?.status==='rejected')return {bookingId,alreadyRejected:true};
  if(!booking.paymentReport)fail('No payment report exists.');
  if(booking.status!=='pending'||reservation.expired(booking,reservation.trustedNow(now)))fail('Reservation expired or closed.');
  tx.update(ref,{paymentStatus:'report_rejected',paymentReport:{...booking.paymentReport,status:'rejected',rejectedAtMs:reservation.trustedNow(now),rejectedBy:actor.uid,rejectionReason:reason},status:['expired','cancelled','canceled'].includes(booking.status)?booking.status:'cancelled',cancellationStatus:'confirmed',updatedAt:FieldValue.serverTimestamp()});
  tx.create(db.collection('auditLogs').doc(`facility_reject_${bookingId}`),buildAuditLog({actorUid:actor.uid,actorRole:'admin',communityId:booking.communityId,action:'facility.payment.reject',targetType:'booking',targetId:bookingId,summary:'Payment report rejected and reservation released',metadata:{reason}}));
  return {bookingId,alreadyRejected:false};
 });
}
module.exports={prepareFacilityPaymentCore,reportFacilityPaymentCore,rejectFacilityPaymentReportCore,referenceFor};

const {createHash} = require('node:crypto');
const {Timestamp, FieldValue} = require('firebase-admin/firestore');
const {RegistrationError, verifiedPhoneAuth} = require('./register_resident');
const {requireOperationalAdmin} = require('./resident_identity');
const {additionalBillId, buildAdditionalBillTerms} = require('./billing_additional');
const {reserveRegisteredInvoiceNumber} = require('./invoice_numbering');
const {historyFor, liability, verifyProjection, settle, retrySettlement, normalizedReference} = require('./payment_v2');
const reservation = require('./facility_reservation');
const hash = value => createHash('sha256').update(JSON.stringify(value)).digest('hex');
const fail = (message, code = 'failed-precondition') => {throw new RegistrationError(code, message);};
function id(value) {
  if (typeof value !== 'string' || !value || value !== value.trim() || value.length > 128 ||
      /[\/\u0000-\u001f\u007f]/.test(value) || ['.', '..'].includes(value)) fail('Invalid identifier.', 'invalid-argument');
  return value;
}
function fields(data, allowed) {
  if (!data || typeof data !== 'object' || Array.isArray(data) || Object.keys(data).some(key => !allowed.includes(key))) {
    fail('Unexpected facility operation fields.', 'invalid-argument');
  }
}
const reconciliation = () => fail('manual_reconciliation_required: reservation is cancelled or expired. If money was received, Community Admin must reconcile it personally; no financial entry was created.');

async function verifyFacilityPaymentCore({db, auth, data, now = Date.now}) {
  fields(data, ['bookingId', 'amountMinor', 'paymentMethod', 'paymentReference', 'receivedAtMs', 'paymentReceived', 'idempotencyKey', 'recordLateReceipt']);
  const bookingId = id(data.bookingId);
  if (data.idempotencyKey != null) id(data.idempotencyKey);
  if (!['cash', 'bank_transfer', 'upi'].includes(data.paymentMethod) || data.paymentReceived !== true ||
      !Number.isSafeInteger(data.amountMinor) || data.amountMinor <= 0 ||
      !Number.isSafeInteger(data.receivedAtMs) || data.receivedAtMs < 0) fail('Confirm the exact payment actually received.', 'invalid-argument');
  const reference = data.paymentReference == null ? null : normalizedReference(data.paymentReference);
  if ((reference !== null && (!reference || reference.length > 200)) ||
      (data.paymentMethod !== 'cash' && !reference)) fail('A valid external transaction reference is required for bank transfer and direct UPI.', 'invalid-argument');
  const result = await db.runTransaction(async tx => {
    const nowMs = reservation.trustedNow(now);
    if (data.receivedAtMs > nowMs) fail('Payment receipt time cannot be in the future.', 'invalid-argument');
    const bookingRef = db.collection('bookings').doc(bookingId);
    const snap = await tx.get(bookingRef), booking = snap.data();
    if (!snap.exists) fail('Booking not found.', 'not-found');
    const communityId = id(booking.communityId);
    const actor = await requireOperationalAdmin(db, auth, communityId, tx);
    if (!reservation.managed(booking) || !Number.isSafeInteger(booking.amountMinor) || booking.amountMinor <= 0) {
      fail('Only new paid facility reservations can be settled by this operation.');
    }
    const residentId = id(booking.userId);
    const billId = additionalBillId(communityId, `facility_${bookingId}`);
    const recordRef = db.collection('paymentSettlementsV2').doc(`facility_settlement_${hash([communityId, bookingId])}`);
    const request = {bookingId, communityId, residentId, amountMinor: data.amountMinor,
      paymentMethod: data.paymentMethod, paymentReference: reference, receivedAtMs: data.receivedAtMs,
      paymentReceived: true};
    if (data.amountMinor !== booking.amountMinor) fail('Payment amount must equal the server-calculated facility amount.', 'invalid-argument');
    const existing = (await tx.get(recordRef)).data();
    if (existing) {
      if (booking.facilitySettlementId !== recordRef.id || booking.facilityBillId !== billId ||
          booking.facilityTransactionId !== existing.transaction?.id || booking.paymentStatus !== 'paid') fail('Facility financial linkage requires reconciliation.');
      return retrySettlement(db, tx, existing, request);
    }
    const terminal = ['cancelled','canceled','expired','rejected'].includes(booking.status);
    const late = terminal || data.receivedAtMs>reservation.expiresAt(booking) || reservation.expired(booking, nowMs) || reservation.startOfBooking(booking,booking.bookingTimeZone)<=nowMs;
    if(data.recordLateReceipt!==undefined&&typeof data.recordLateReceipt!=='boolean')fail('Invalid late receipt confirmation.','invalid-argument');
    if(late || data.recordLateReceipt===true){if(!terminal && (reservation.expired(booking,nowMs)||reservation.startOfBooking(booking,booking.bookingTimeZone)<=nowMs)){tx.update(bookingRef,{status:'expired',updatedAt:FieldValue.serverTimestamp()});return {unavailable:true};}reconciliation();}
    if (!late && (booking.status !== 'pending' || !['awaiting_payment','payment_reported'].includes(booking.paymentStatus))) {
      if (['cancelled', 'canceled', 'expired', 'rejected'].includes(booking.status)) return {unavailable: true};
      fail('Reservation is not awaiting payment.');
    }
    const resident = (await tx.get(db.collection('users').doc(residentId))).data();
    if (resident?.uid !== residentId || resident.role !== 'resident' || resident.communityId !== communityId ||
        resident.flatId !== booking.flatId || resident.buildingId !== booking.buildingId) {
      fail('Booking resident assignment changed; manual reconciliation is required.');
    }
    const flat = (await tx.get(db.collection('flats').doc(id(booking.flatId)))).data();
    const building = (await tx.get(db.collection('buildings').doc(id(booking.buildingId)))).data();
    if (flat?.communityId !== communityId || flat.buildingId !== booking.buildingId || building?.communityId !== communityId) fail('Invalid booking unit scope.');
    if(!late){
      const helpers=require('./amenity_booking');
      const day=helpers.dayBounds(booking.date.toMillis(),booking.bookingTimeZone,null);
      const slotKey=helpers.bookingSlotKey(helpers.bookingDayKey(communityId,booking.amenityId,day.key),booking.timeSlot);
      const slotRef=db.collection('amenityBookingSlots').doc(slotKey);await tx.get(slotRef);
      const amenity=helpers.requireAmenityData(await tx.get(db.collection('amenities').doc(id(booking.amenityId))),resident);
      const others=(await helpers.scopedBookingQuery(db,resident,booking.amenityId,[day],booking.bookingTimeZone,tx,nowMs)).filter(b=>b.id!==bookingId);
      if(!helpers.availabilityForSlot(amenity,others,booking.timeSlot,booking.numberOfPeople||1).available)fail('The facility slot is unavailable. No settlement was recorded.');
      // Sharing the capacity guard serializes settlement with slot mutations.
      var capacityGuard=slotRef;
    }
    const history = await historyFor(db, tx, {communityId, residentId, currency: 'INR'});
    const accountBills = await tx.get(db.collection('bills').where('schemaVersion', '==', 2)
      .where('communityId', '==', communityId).where('residentId', '==', residentId).limit(201));
    const billDocs = accountBills.docs.filter(doc => doc.ref.path === `bills/${doc.id}`);
    if (billDocs.length >= 200) fail('account_liability_limit: account reconciliation is required before another bill can be issued.');
    for (const doc of billDocs) {
      const scope = {communityId, residentId, currency: 'INR'};
      await verifyProjection(db, tx, await liability(db, tx, doc, scope), scope, history, nowMs);
    }
    const billRef = db.collection('bills').doc(billId);
    if ((await tx.get(billRef)).exists || booking.facilityBillId || booking.facilityTransactionId || booking.facilitySettlementId) fail('Orphan facility charge requires reconciliation.');
    const zone = booking.bookingTimeZone;
    const parts = Object.fromEntries(new Intl.DateTimeFormat('en-CA', {timeZone: zone, year: 'numeric', month: '2-digit', day: '2-digit'})
      .formatToParts(new Date(nowMs)).map(part => [part.type, part.value]));
    const day = `${parts.year}-${parts.month}-${parts.day}`, period = day.slice(0, 7);
    const chargeLines = [{lineId: 'facility', code: 'custom', label: `Facility booking: ${booking.amenityName}`.replace(/\s+/g, ' ').slice(0, 80), amountMinor: booking.amountMinor}];
    const terms = buildAdditionalBillTerms({amountMinor: booking.amountMinor, billingPeriod: period,
      timeZone: zone, dueDateKey: day, chargeLines});
    const reason = `Verified facility booking ${bookingId}`;
    const requestHash = hash([communityId, bookingId, residentId, booking.amountMinor, chargeLines]);
    const dueDate = Timestamp.fromDate(new Date(`${day}T00:00:00Z`));
    const invoice = await reserveRegisteredInvoiceNumber({db, transaction: tx, communityId,
      community: actor.community, year: Number(parts.year)});
    const shared = {...terms, invoiceNumber: invoice.number, additionalRequestHash: requestHash,
      additionalBillReason: reason, communityId, residentId, flatId: booking.flatId,
      buildingId: booking.buildingId, dueDate, createdAt: Timestamp.fromMillis(nowMs), facilityBookingId: bookingId};
    const bill = {...shared, adminId: actor.uid, residentName: booking.userName || 'Resident',
      flatLabel: booking.flatLabel || booking.flatId, amount: booking.amountMinor / 100,
      chargeBreakdown: Object.fromEntries(terms.chargeLines.map(line => [line.label, line.amountMinor / 100])),
      month: new Intl.DateTimeFormat('en-US', {timeZone: zone, month: 'long'}).format(new Date(nowMs)),
      year: parts.year, type: 'combined', status: 'pending', paidAt: null};
    const scope = {communityId, residentId, currency: 'INR'};
    const facilityVerification = {bookingId, billId, paymentReceived: true, verifiedBy: actor.uid,
      verifiedAtMs: nowMs, receivedAtMs: data.receivedAtMs, paymentMethod: data.paymentMethod};
    // settle reads duplicate guards before its first write. All issuance writes
    // follow it, so no transaction ever reads after writing or exposes an unpaid bill.
    const settled = await settle(db, tx, {scope, request, source: {
      sourceType: {cash: 'admin_cash', bank_transfer: 'bank_transfer', upi: 'admin_verified_upi'}[data.paymentMethod],
      sourceId: recordRef.id, sourceState: data.paymentMethod === 'upi' ? 'approved' : 'received', method: data.paymentMethod},
      entries: [{bill, billId, ref: billRef, outstandingAmountMinor: booking.amountMinor}], history, recordRef,
      uid: actor.uid, nowMs, beforeWrites: () => {
        if (!late && (reservation.expired(booking, reservation.trustedNow(now)) || reservation.startOfBooking(booking,booking.bookingTimeZone)<=reservation.trustedNow(now))) reconciliation();
      }, newBill: {ref: billRef, data: bill}, facilityVerification,
      ...(data.paymentMethod !== 'cash' ? {bankCreditGuard: {
        ref: db.collection('communityBankCreditGuardsV2').doc(`bank_credit_v2_${hash([communityId, reference])}`),
        bankCreditReference: reference, paymentId: recordRef.id}} : {})});
    tx.set(invoice.counterRef, invoice.counterData);
    tx.create(db.collection(`bills/${billId}/revisions`).doc('revision_1'), {...shared, billId, revisionId: 'revision_1'});
    if(capacityGuard)tx.set(capacityGuard,{updatedAt:FieldValue.serverTimestamp()},{merge:true});
    tx.update(bookingRef, {status: late ? (terminal ? booking.status : 'expired') : 'confirmed', paymentStatus: 'paid', facilityBillId: billId,
      facilityTransactionId: settled.transactionId, facilitySettlementId: recordRef.id,
      paymentMethod: data.paymentMethod, paymentVerifiedBy: actor.uid, paymentVerifiedAt: Timestamp.fromMillis(nowMs),
      updatedAt: FieldValue.serverTimestamp()});
    return {...settled, bookingId, billId, invoiceNumber: invoice.number};
  });
  if (result.unavailable) reconciliation();
  return result;
}

async function reservationLifecycle({db, auth, data, now = Date.now}, operation) {
  fields(data, ['bookingId', ...(operation === 'cancel' ? ['reason'] : [])]);
  const bookingId = id(data.bookingId), {uid} = verifiedPhoneAuth(auth);
  if (data.reason != null && (typeof data.reason !== 'string' || data.reason.length > 500)) fail('Invalid cancellation reason.', 'invalid-argument');
  return db.runTransaction(async tx => {
    const ref = db.collection('bookings').doc(bookingId), snapshot = await tx.get(ref), booking = snapshot.data();
    if (!snapshot.exists) fail('Booking not found.', 'not-found');
    if (operation === 'cancel') await requireOperationalAdmin(db, auth, id(booking.communityId), tx);
    else {
      const user = (await tx.get(db.collection('users').doc(uid))).data();
      if (!(user?.uid === uid && user.role === 'resident' && booking.userId === uid && user.communityId === booking.communityId)) {
        await requireOperationalAdmin(db, auth, id(booking.communityId), tx);
      }
    }
    if (!reservation.managed(booking) && !(operation==='cancel'&&booking.cancellationStatus==='requested')) fail('Use the legacy booking lifecycle for this booking.');
    const timedOut = reservation.expired(booking, reservation.trustedNow(now));
    if (['cancelled', 'expired'].includes(booking.status) || (operation === 'expire' && !timedOut)) {
      return {bookingId, status: booking.status, changed: false};
    }
    if (!['pending', 'confirmed', 'approved'].includes(booking.status)) fail('Booking cannot be cancelled.');
    const status = timedOut ? 'expired' : 'cancelled';
    if(operation==='cancel')tx.create(db.collection('auditLogs').doc(`facility_cancel_${bookingId}`),require('./audit_log').buildAuditLog({actorUid:uid,actorRole:'admin',communityId:booking.communityId,action:'facility.booking.cancel',targetType:'booking',targetId:bookingId,summary:'Admin confirmed cancellation without refund',metadata:{reason:data.reason||''}}));
    tx.update(ref, {status, ...(booking.paymentStatus === 'awaiting_payment' ? {paymentStatus: status} : {}),
      ...(operation === 'cancel' ? {cancellationDate: FieldValue.serverTimestamp(), cancellationReason: data.reason || booking.cancellationReason || '', cancellationStatus:'confirmed'} : {}),
      updatedAt: FieldValue.serverTimestamp()});
    return {bookingId, status, changed: true};
  });
}
const expireAmenityReservationCore = args => reservationLifecycle(args, 'expire');
const cancelAdminAmenityBookingCore = args => reservationLifecycle(args, 'cancel');
module.exports = {id, fields, verifyFacilityPaymentCore, expireAmenityReservationCore, cancelAdminAmenityBookingCore};

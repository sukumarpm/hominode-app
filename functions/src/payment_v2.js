const {createHash} = require('node:crypto');
const {FieldValue, Timestamp} = require('firebase-admin/firestore');
const {RegistrationError} = require('./register_resident');
const {requireOperationalAdmin} = require('./resident_identity');
const {buildAuditLog} = require('./audit_log');
const {validateChargeLines, monthlyBillIdV2} = require('./billing_batch');
const {assertV2SettlementReady} = require('./billing_revision');
const ledger = require('./billing_v2_ledger');
const {createPaymentNotificationWrites} = require('./payment_v2_notifications');

const MAX_ALLOCATIONS = 20;
const MAX_ACCOUNT_BILLS = 200;
const MAX_HISTORY_DOCUMENTS = 2000;
const METHODS = {cash: 'admin_cash', bank_transfer: 'bank_transfer', cheque: 'cheque'};
const EXTENSIONS = ['jpg', 'jpeg', 'png', 'heic', 'heif'];
const stamp = () => FieldValue.serverTimestamp();
const hash = value => createHash('sha256').update(JSON.stringify(value)).digest('hex');
const fail = (message, code = 'failed-precondition') => {throw new RegistrationError(code, message);};
const check = (condition, message) => {if (!condition) fail(message);};
const validId = value => typeof value === 'string' && value.length > 0 && value === value.trim() &&
  Buffer.byteLength(value, 'utf8') <= 128 && !/[\/\u0000-\u001f\u007f]/.test(value) &&
  !['.', '..'].includes(value) && !/^__.*__$/.test(value) && Buffer.from(value).toString() === value;
function id(value) {if (!validId(value)) fail('Invalid identifier.', 'invalid-argument'); return value;}
function input(data, allowed) {
  if (!data || typeof data !== 'object' || Array.isArray(data) || Object.keys(data).some(key => !allowed.includes(key))) {
    fail('Unexpected V2 payment fields.', 'invalid-argument');
  }
}
function amount(value) {
  if (!Number.isSafeInteger(value) || value <= 0) fail('A positive safe integer amountMinor is required.', 'invalid-argument');
  return value;
}
function reference(value) {
  if (value == null) return null;
  if (typeof value !== 'string' || !value.trim() || value.trim().length > 200) fail('Invalid payment reference.', 'invalid-argument');
  return value.trim();
}
function normalizedReference(value) {
  return typeof value === 'string' ? value.trim().normalize('NFKC').toUpperCase() : '';
}
function authUid(auth) {if (!validId(auth?.uid)) fail('Authentication is required.', 'unauthenticated'); return auth.uid;}
const rootDocs = (snapshot, name) => snapshot.docs.filter(doc => doc.ref.path === `${name}/${doc.id}`);
function overdue(bill, nowMs) {
  try {
    const parts = new Intl.DateTimeFormat('en-US', {timeZone: bill.timeZone, calendar: 'gregory', numberingSystem: 'latn',
      year: 'numeric', month: '2-digit', day: '2-digit'}).formatToParts(new Date(nowMs));
    const date = Object.fromEntries(parts.map(part => [part.type, part.value]));
    return `${date.year.padStart(4, '0')}-${date.month}-${date.day}` > bill.dueDateKey;
  } catch (_) {fail('Invalid bill due-date context.');}
}
function projection(bill, billId, history, nowMs) {
  return ledger.calculateBillProjection({amountMinor: bill.amountMinor, currency: 'INR',
    paidAmountMinor: history.payments.paidByBill[billId] || 0,
    creditAppliedMinor: history.credits.creditAppliedByBill[billId] || 0, isOverdue: overdue(bill, nowMs)});
}
async function liability(db, tx, doc, scope) {
  const bill = doc.data(), billId = doc.id;
  if (bill?.schemaVersion === 2 && bill.billingKind === 'ad_hoc') {
    // Additional Bills have their own deterministic operation identity and
    // immutable revision, but no monthly billing batch.
    const valid = bill.communityId === scope.communityId &&
      bill.residentId === scope.residentId && bill.currency === 'INR' &&
      ['flatId', 'buildingId', 'currentRevisionId'].every(key => validId(bill[key])) &&
      typeof bill.billingPeriod === 'string' && /^\d{4}-(0[1-9]|1[0-2])$/.test(bill.billingPeriod) &&
      typeof bill.additionalRequestHash === 'string' && /^[0-9a-f]{64}$/.test(bill.additionalRequestHash) &&
      typeof bill.additionalBillReason === 'string' && !!bill.additionalBillReason.trim() &&
      billId.startsWith('additional_') && /^[0-9a-f]{64}$/.test(billId.slice('additional_'.length)) &&
      bill.currentRevisionId === 'revision_1' && bill.revisionNo === 1 &&
      Number.isSafeInteger(bill.amountMinor) && bill.amountMinor > 0 &&
      [bill.paidAmountMinor, bill.creditAppliedMinor, bill.outstandingAmountMinor].every(Number.isSafeInteger) &&
      typeof bill.dueDateKey === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(bill.dueDateKey) &&
      typeof bill.timeZone === 'string' && !!bill.timeZone &&
      bill.createdAt instanceof Timestamp && bill.dueDate instanceof Timestamp &&
      (bill.userId == null || bill.userId === scope.residentId);
    check(valid, 'additional_bill_identity_mismatch');
    const revision = (await tx.get(db.collection(`bills/${billId}/revisions`).doc('revision_1'))).data();
    check(revision?.schemaVersion === 2 && revision.billId === billId &&
      revision.revisionId === 'revision_1' && revision.billingKind === 'ad_hoc' &&
      ['communityId', 'residentId', 'flatId', 'buildingId', 'billingPeriod',
        'amountMinor', 'currency', 'additionalRequestHash', 'additionalBillReason',
        'dueDateKey', 'timeZone', 'revisionNo'].every(key => revision[key] === bill[key]) &&
      revision.dueDate instanceof Timestamp && revision.dueDate.isEqual(bill.dueDate),
      'additional_bill_revision_mismatch');
    try {
      const a = validateChargeLines(bill.chargeLines);
      const b = validateChargeLines(revision.chargeLines);
      check(a.amountMinor === bill.amountMinor && b.amountMinor === bill.amountMinor &&
        JSON.stringify(a.chargeLines) === JSON.stringify(b.chargeLines), 'additional_bill_revision_mismatch');
    } catch (_) { fail('additional_bill_revision_mismatch'); }
    return {bill, billId, ref: doc.ref};
  }
  check(bill?.schemaVersion === 2 && bill.currency === 'INR' && bill.billingKind === 'recurring' &&
    bill.communityId === scope.communityId && bill.residentId === scope.residentId &&
    ['billingBatchId', 'currentRevisionId', 'flatId', 'buildingId'].every(key => validId(bill[key])) &&
    typeof bill.billingPeriod === 'string' && /^\d{4}-(0[1-9]|1[0-2])$/.test(bill.billingPeriod) &&
    billId === monthlyBillIdV2(scope.communityId, bill.flatId, bill.billingPeriod) &&
    (bill.userId == null || bill.userId === scope.residentId), 'bill_identity_mismatch');
  const batch = (await tx.get(db.collection('billingBatches').doc(bill.billingBatchId))).data();
  assertV2SettlementReady({bill, batch, billingBatchId: bill.billingBatchId});
  check(batch.currency === 'INR' && batch.billingPeriod === bill.billingPeriod && batch.revisionNo === bill.revisionNo,
    'bill_batch_mismatch');
  const previous = (await tx.get(db.collection(`bills/${billId}/revisions`).doc(bill.currentRevisionId))).data();
  check(previous?.schemaVersion === 2 && previous.billId === billId && previous.revisionId === bill.currentRevisionId &&
    ['billingBatchId', 'communityId', 'residentId', 'flatId', 'buildingId', 'currency', 'billingKind', 'billingPeriod',
      'revisionNo', 'amountMinor', 'appliedBatchRevisionId', 'dueDateKey', 'timeZone'].every(key => previous[key] != null && previous[key] === bill[key]) &&
    Number.isSafeInteger(bill.revisionNo) && bill.revisionNo > 0 &&
    bill.dueDate instanceof Timestamp && previous.dueDate instanceof Timestamp && bill.dueDate.isEqual(previous.dueDate) &&
    typeof bill.dueDateKey === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(bill.dueDateKey) &&
    typeof bill.timeZone === 'string' && !!bill.timeZone && bill.createdAt instanceof Timestamp,
  'previous_bill_revision_mismatch');
  try {
    const a = validateChargeLines(bill.chargeLines), b = validateChargeLines(previous.chargeLines);
    check(a.amountMinor === bill.amountMinor && b.amountMinor === previous.amountMinor &&
      JSON.stringify(a.chargeLines) === JSON.stringify(b.chargeLines), 'previous_bill_revision_mismatch');
  } catch (_) {fail('previous_bill_revision_mismatch');}
  return {bill, billId, ref: doc.ref};
}
function financialDocs(snapshot, name, scope) {
  return rootDocs(snapshot, name).map(doc => {
    const value = doc.data();
    check(value.id === doc.id && value.schemaVersion === 2 && value.communityId === scope.communityId &&
      value.residentId === scope.residentId && value.currency === scope.currency, 'invalid_financial_history');
    return value;
  });
}
function summarize(scope, transactions, allocations, credits) {
  try {
    return {payments: ledger.summarizeAllocations({...scope, transactions, events: allocations}),
      credits: ledger.summarizeCreditEntries({...scope, entries: credits})};
  } catch (_) {fail('invalid_financial_history');}
}
async function historyFor(db, tx, scope) {
  const events = {};
  for (const name of ['paymentTransactions', 'paymentAllocations', 'residentCreditEntries']) {
    events[name] = financialDocs(await tx.get(db.collection(name).where('communityId', '==', scope.communityId)
      .where('residentId', '==', scope.residentId).limit(MAX_HISTORY_DOCUMENTS + 1)), name, scope);
    check(events[name].length <= MAX_HISTORY_DOCUMENTS, 'financial_history_limit: account reconciliation is required');
  }
  const history = summarize(scope, events.paymentTransactions, events.paymentAllocations, events.residentCreditEntries);
  const accountRef = db.collection('residentFinancialAccounts').doc(ledger.residentFinancialAccountId(scope));
  const account = (await tx.get(accountRef)).data();
  if (account) {
    check(account.schemaVersion === 2 && account.id === accountRef.id && account.communityId === scope.communityId &&
      account.residentId === scope.residentId && account.currency === scope.currency &&
      Number.isSafeInteger(account.version) && account.version >= 0 && Number.isSafeInteger(account.version + 1), 'invalid_financial_account');
    check(account.availableCreditMinor === history.credits.availableCreditMinor, 'account_projection_mismatch');
  } else check(history.credits.availableCreditMinor === 0, 'account_projection_mismatch');
  return {...history, ...events, accountRef, account};
}
async function verifyProjection(db, tx, entry, scope, history, nowMs) {
  for (const name of ['paymentAllocations', 'residentCreditEntries']) {
    const events = financialDocs(await tx.get(db.collection(name).where('billId', '==', entry.billId)
      .limit(MAX_HISTORY_DOCUMENTS + 1)), name, scope);
    check(events.length <= MAX_HISTORY_DOCUMENTS, 'financial_history_limit');
  }
  const expected = projection(entry.bill, entry.billId, history, nowMs);
  check(['paidAmountMinor', 'creditAppliedMinor', 'outstandingAmountMinor'].every(key => expected[key] === entry.bill[key]),
    'ledger_projection_mismatch');
  return {...entry, outstandingAmountMinor: expected.outstandingAmountMinor};
}
function proofContext(proof, paymentId) {
  check(proof?.schemaVersion === 2 && proof.id === paymentId && proof.provider === 'direct_upi' && proof.method === 'upi' &&
    proof.verificationMode === 'manual' && proof.evidenceType === 'receipt' && proof.currency === 'INR' &&
    ['billId', 'communityId', 'residentId', 'submittedBillRevisionId'].every(key => validId(proof[key])) &&
    proof.userId === proof.residentId && Number.isSafeInteger(proof.submittedAmountMinor) && proof.submittedAmountMinor > 0 &&
    proof.submittedAt instanceof Timestamp, 'invalid_v2_proof');
  const prefix = `payment_receipts/${proof.communityId}/${proof.billId}/${proof.residentId}/${paymentId}`;
  check(EXTENSIONS.some(extension => proof.receiptPath === `${prefix}.${extension}`), 'Receipt path does not match this proof.');
  check(proof.amountContractVersion == null || proof.amountContractVersion === 2, 'invalid_v2_proof');
  return {paymentId, billId: proof.billId, communityId: proof.communityId, residentId: proof.residentId,
    amountMinor: proof.submittedAmountMinor, submittedBillRevisionId: proof.submittedBillRevisionId,
    submittedAt: proof.submittedAt.toMillis(), receiptPath: proof.receiptPath,
    paymentReference: reference(proof.paymentReference),
    ...(proof.amountContractVersion === 2 ? {amountContractVersion: 2} : {})};
}
async function receiptEvidence(bucket, proof) {
  let metadata;
  try {[metadata] = await bucket.file(proof.receiptPath).getMetadata();} catch (error) {
    if (Number(error.code) === 404) fail('The submitted receipt object does not exist.');
    throw error;
  }
  const context = metadata.metadata || {};
  check(metadata.name === proof.receiptPath && metadata.generation && Number.isFinite(Number(metadata.size)) &&
    Number(metadata.size) > 0 && Number(metadata.size) < 10 * 1024 * 1024 &&
    /^image\/(jpeg|jpg|png|heic|heif)$/.test(metadata.contentType || '') && context.paymentId === proof.id &&
    context.billId === proof.billId && context.communityId === proof.communityId && context.residentUid === proof.residentId,
  'Receipt object does not match the submitted payment evidence.');
  // Storage receipt paths are create-only. Pin the exact evidence generation.
  return {receiptGeneration: String(metadata.generation), receiptBucket: bucket.name};
}

// Preparation captures the payment intent before the resident uploads evidence.
// V2 proofs are deliberately outside payments, so V1 review cannot process them.
async function preparePaymentProofV2Core({db, auth, data, now = Date.now, allowBankReport = false}) {
  const uid = authUid(auth);
  input(data, ['billId', 'submittedAmountMinor', 'submittedBillRevisionId', 'idempotencyKey', 'receiptExtension', 'paymentReference', 'amountContractVersion', 'reportMode']);
  // reportMode is set only by the new reportDirectUpiPaymentV2Core wrapper.
  // A resident's report is NOT confirmation of a bank credit.
  if (data.reportMode != null && data.reportMode !== 'bank_pending') fail('Unsupported payment report mode.', 'invalid-argument');
  const bankReport = data.reportMode === 'bank_pending';
  if (bankReport && !allowBankReport) fail('Payment reports require the dedicated callable.', 'invalid-argument');
  if (data.amountContractVersion != null && data.amountContractVersion !== 2) fail('Unsupported payment amount contract.', 'invalid-argument');
  const request = {billId: id(data.billId), submittedAmountMinor: amount(data.submittedAmountMinor),
    submittedBillRevisionId: id(data.submittedBillRevisionId), idempotencyKey: id(data.idempotencyKey),
    ...(bankReport ? {reportMode: 'bank_pending'} : {receiptExtension: data.receiptExtension}),
    paymentReference: reference(data.paymentReference),
    ...(data.amountContractVersion === 2 ? {amountContractVersion: 2} : {})};
  if (!bankReport && !EXTENSIONS.includes(request.receiptExtension)) fail('Invalid receipt extension.', 'invalid-argument');
  if (bankReport && data.receiptExtension != null) fail('Bank reports do not accept receipt upload fields.', 'invalid-argument');
  const paymentId = `proof_v2_${hash([uid, request.idempotencyKey])}`;
  const ref = db.collection('paymentProofsV2').doc(paymentId);
  return db.runTransaction(async tx => {
    const existing = (await tx.get(ref)).data();
    if (existing) {
      check(existing.residentId === uid && existing.requestHash === hash(request), 'idempotency_conflict');
      return {paymentId, receiptPath: existing.receiptPath ?? null, status: existing.status};
    }
    const doc = await tx.get(db.collection('bills').doc(request.billId)), bill = doc.data();
    check(bill?.residentId === uid, 'Bill does not belong to this resident.');
    // Different idempotency keys must contend on the same document, not just
    // query an initially empty proof collection. The referenced proof's status
    // is authoritative, so rejection/completion permits a later fresh intent
    // without an old reviewer being able to clear a newer reservation.
    const guardRef = db.collection('paymentProofGuardsV2').doc(`proof_guard_v2_${hash([uid, request.billId])}`);
    const guard = (await tx.get(guardRef)).data();
    if (guard) {
      check(guard.schemaVersion === 2 && guard.residentId === uid && guard.billId === request.billId &&
        guard.communityId === bill.communityId && validId(guard.paymentId), 'invalid_pending_proof_guard');
      const guardedProof = (await tx.get(db.collection('paymentProofsV2').doc(guard.paymentId))).data();
      check(guardedProof?.id === guard.paymentId && guardedProof.residentId === uid &&
        guardedProof.billId === request.billId && guardedProof.communityId === bill.communityId &&
        ['pending', 'failed', 'completed'].includes(guardedProof.status), 'invalid_pending_proof_guard');
      check(guardedProof.status !== 'pending', 'payment_proof_already_pending: this resident already has a pending proof for this bill');
    }
    // Include pending proofs created before guards were introduced.
    const pending = await tx.get(db.collection('paymentProofsV2').where('residentId', '==', uid)
      .where('billId', '==', request.billId).where('status', '==', 'pending').limit(1));
    check(pending.empty, 'payment_proof_already_pending: this resident already has a pending proof for this bill');
    const resident = (await tx.get(db.collection('users').doc(uid))).data();
    const community = (await tx.get(db.collection('communities').doc(id(bill.communityId)))).data();
    check(resident?.uid === uid && resident.role === 'resident' && community?.isActive === true, 'Resident/community is unavailable.');
    const scope = {communityId: bill.communityId, residentId: uid, currency: 'INR'};
    const entry = await liability(db, tx, doc, scope), history = await historyFor(db, tx, scope);
    const nowMs = now();
    const checked = await verifyProjection(db, tx, entry, scope, history, nowMs);
    check(bill.currentRevisionId === request.submittedBillRevisionId, 'Bill revision changed; refresh before preparing payment.');
    check(checked.outstandingAmountMinor > 0, 'This bill has no outstanding liability.');
    if (request.amountContractVersion !== 2) {
      check(request.submittedAmountMinor === checked.outstandingAmountMinor,
        'submitted_amount_mismatch: legacy submittedAmountMinor must equal the current outstandingAmountMinor; refresh before preparing payment');
    }
    const receiptPath = bankReport ? null :
      `payment_receipts/${scope.communityId}/${request.billId}/${uid}/${paymentId}.${request.receiptExtension}`;
    tx.create(ref, {schemaVersion: 2, id: paymentId, ...scope, userId: uid, billId: request.billId,
      submittedAmountMinor: request.submittedAmountMinor, submittedBillRevisionId: request.submittedBillRevisionId,
      ...(request.amountContractVersion === 2 ? {amountContractVersion: 2} : {}),
      submittedAt: Timestamp.fromMillis(nowMs), provider: 'direct_upi', method: 'upi', verificationMode: 'manual',
      evidenceType: bankReport ? 'bank_credit_report' : 'receipt', status: 'pending',
      ...(receiptPath ? {receiptPath} : {}), paymentReference: request.paymentReference, requestHash: hash(request)});
    tx.set(guardRef, {schemaVersion: 2, communityId: scope.communityId, residentId: uid,
      billId: request.billId, paymentId, updatedAt: stamp()});
    return {paymentId, receiptPath, status: 'pending'};
  });
}
// Evidence-free payment reporting. This core only creates a pending claim;
// existing verification deliberately rejects it until bank-credit confirmation is implemented.
async function reportDirectUpiPaymentV2Core({db, auth, data, now = Date.now}) {
  input(data, ['billId', 'submittedAmountMinor', 'submittedBillRevisionId', 'idempotencyKey', 'paymentReference', 'amountContractVersion']);
  return preparePaymentProofV2Core({db, auth, now, allowBankReport: true, data: {...data, reportMode: 'bank_pending'}});
}
function eventWrites(record) {
  return [{collection: 'paymentTransactions', event: record.transaction},
    ...record.allocationEvents.map(event => ({collection: 'paymentAllocations', event})),
    ...record.creditEntries.map(event => ({collection: 'residentCreditEntries', event}))];
}
async function retrySettlement(db, tx, existing, request) {
  check(existing.requestHash === hash(request), 'idempotency_conflict');
  for (const {collection, event} of eventWrites(existing)) {
    const saved = (await tx.get(db.collection(collection).doc(event.id))).data();
    check(!!saved, 'incomplete_settlement_history');
    try {ledger.assertImmutableRetry(saved, event);} catch (_) {fail('immutable_financial_conflict');}
  }
  return {...existing.result, alreadyCompleted: true};
}
function audit(uid, scope, transaction, plan, proofVerification, facilityVerification) {
  const metadata = proofVerification ? {
    transactionId: transaction.id, residentId: scope.residentId, amountMinor: transaction.amountMinor,
    claimedAmountMinor: proofVerification.claimedAmountMinor,
    confirmedAmountMinor: proofVerification.confirmedAmountMinor,
    amountMismatch: proofVerification.amountMismatch,
    amountConfirmationMode: proofVerification.amountConfirmationMode,
    allocatedBillIds: plan.allocations.map(a => a.billId),
    allocatedAmountsMinor: plan.allocations.map(a => String(a.amountMinor)),
    excessCreditMinor: plan.unallocatedAmountMinor, paymentMethod: transaction.method,
    referenceReviewRequired: proofVerification.referenceReviewRequired,
  } : {transactionId: transaction.id, residentId: scope.residentId,
    amountMinor: transaction.amountMinor, allocatedBillIds: plan.allocations.map(a => a.billId),
    allocatedAmountsMinor: plan.allocations.map(a => String(a.amountMinor)), excessCreditMinor: plan.unallocatedAmountMinor,
    paymentMethod: transaction.method, paymentReference: transaction.reference};
  if (facilityVerification) Object.assign(metadata, {bookingId: facilityVerification.bookingId,
    facilityBillId: facilityVerification.billId, verificationMode: 'admin_attested_facility'});
  return buildAuditLog({actorUid: uid, actorRole: 'admin', communityId: scope.communityId,
    action: transaction.method === 'upi' ? 'payment_v2.verify' : 'payment_v2.offline', targetType: 'paymentTransaction',
    targetId: transaction.id, summary: 'V2 payment settled', metadata});
}
async function settle(db, tx, {scope, request, source, entries, history, recordRef, uid, nowMs, proofRef, evidence, priorityBillId, bankCreditGuard, newBill, facilityVerification, beforeWrites}) {
  const plan = ledger.planPaymentAllocations({...scope, amountMinor: request.amountMinor,
    ...(priorityBillId ? {priorityBillId} : {}), liabilities: entries.map(entry => ({
    ...scope, billId: entry.billId, schemaVersion: 2, eligible: true, issued: true, outstandingAmountMinor: entry.outstandingAmountMinor,
    billingPeriod: entry.bill.billingPeriod, dueDateMs: entry.bill.dueDate.toMillis(), createdAtMs: entry.bill.createdAt.toMillis(),
  }))});
  check(plan.allocations.length <= MAX_ALLOCATIONS, `split_payment_required: at most ${MAX_ALLOCATIONS} bill allocations per payment`);
  const transaction = ledger.buildPaymentTransaction({...scope, ...source, amountMinor: request.amountMinor,
    reference: request.paymentReference, receivedAt: facilityVerification ? request.receivedAtMs : nowMs, createdAt: nowMs});
  const allocationEvents = plan.allocations.map(a => ledger.buildAllocationEvent({...scope, ...a, transactionId: transaction.id,
    eventType: 'allocation', sourceType: 'payment_allocation', sourceId: transaction.id, createdAt: nowMs}));
  const creditEntries = plan.unallocatedAmountMinor ? [ledger.buildCreditEntry({...scope, eventType: 'issued', sourceType: 'payment_excess',
    sourceId: transaction.id, transactionId: transaction.id, amountMinor: plan.unallocatedAmountMinor, createdAt: nowMs})] : [];
  const next = summarize(scope, [...history.paymentTransactions, transaction], [...history.paymentAllocations, ...allocationEvents],
    [...history.residentCreditEntries, ...creditEntries]);
  const result = {success: true, transactionId: transaction.id, allocations: plan.allocations,
    excessCreditMinor: plan.unallocatedAmountMinor, alreadyCompleted: false,
    ...(facilityVerification ? {bookingId: facilityVerification.bookingId,
      billId: facilityVerification.billId, invoiceNumber: newBill.data.invoiceNumber} : {})};
  const record = {schemaVersion: 2, requestHash: hash(request), transaction, allocationEvents, creditEntries, result,
    createdBy: uid, createdAt: Timestamp.fromMillis(nowMs),
    ...(facilityVerification ? {facilityVerification} : {}),
    ...(proofRef ? {claimedAmountMinor: request.claimedAmountMinor ?? request.amountMinor,
      confirmedAmountMinor: request.amountMinor, amountMismatch: (request.claimedAmountMinor ?? request.amountMinor) !== request.amountMinor,
      amountConfirmationMode: request.amountConfirmationMode || 'legacy_exact_balance_fallback',
      ...(bankCreditGuard ? {bankCreditReference: bankCreditGuard.bankCreditReference,
        bankCreditDate: request.bankCreditDate, bankCreditVerifiedBy: uid} : {}), reviewedBy: uid,
      reviewedAt: Timestamp.fromMillis(nowMs), referenceReviewRequired: !normalizedReference(request.paymentReference)} : {})};
  const normalizedPaymentReference = normalizedReference(request.paymentReference);
  const paymentReferenceGuardRef = normalizedPaymentReference
    ? db.collection('paymentReferenceGuardsV2').doc(`payment_reference_v2_${hash([scope.communityId, scope.residentId, normalizedPaymentReference])}`)
    : null;
  if (normalizedPaymentReference) {
    check(!history.paymentTransactions.some(item => normalizedReference(item.reference) === normalizedPaymentReference),
      'duplicate_payment_reference: this reference is already recorded for the resident account');
    check(!(await tx.get(paymentReferenceGuardRef)).exists,
      'duplicate_payment_reference: this reference is already recorded for the resident account');
  }
  // Use the same community-wide bank transaction guard for both screenshot-backed
  // and bank-reported UPI proofs whenever a reference is available. Without a
  // reference, manual review remains mandatory and automatic deduplication is
  // inherently impossible; the legacy no-reference approval path is unchanged.
  const sharedBankGuardRef = bankCreditGuard?.ref || (proofRef && normalizedPaymentReference
    ? db.collection('communityBankCreditGuardsV2')
      .doc(`bank_credit_v2_${hash([scope.communityId, normalizedPaymentReference])}`)
    : null);
  if (sharedBankGuardRef) {
    check(!(await tx.get(sharedBankGuardRef)).exists,
      'duplicate_bank_credit: bank transaction is already matched in this community');
  }
  // Every deterministic document is checked before any write. An orphan record
  // cannot be imported as a fresh receipt of money or applied a second time.
  for (const {collection, event} of eventWrites(record)) {
    const existing = (await tx.get(db.collection(collection).doc(event.id))).data();
    if (existing) {
      try {ledger.assertImmutableRetry(existing, event);} catch (_) {fail('immutable_financial_conflict');}
      fail('orphan_financial_source');
    }
  }
  const auditRef = db.collection('auditLogs').doc(recordRef.id);
  check(!(await tx.get(auditRef)).exists, 'immutable_audit_conflict');
  const auditEntry = audit(uid, scope, transaction, plan, proofRef ? record : null, facilityVerification);
  if (beforeWrites) beforeWrites();
  const paymentEventType = facilityVerification ? 'facility_payment_verified' : proofRef ? 'payment_proof_verified' : 'offline_payment_settled';
  createPaymentNotificationWrites(tx, db, paymentEventType, transaction.id, {
    communityId: scope.communityId,
    recipientUid: scope.residentId,
    confirmedAmountMinor: transaction.amountMinor,
    method: transaction.method,
  }, nowMs);
  const updates = plan.allocations.map(a => {
    const entry = entries.find(e => e.billId === a.billId);
    return {ref: entry.ref, value: projection(entry.bill, entry.billId, next, nowMs)};
  });
  for (const {collection, event} of eventWrites(record)) tx.create(db.collection(collection).doc(event.id), event);
  if (paymentReferenceGuardRef) tx.create(paymentReferenceGuardRef, {schemaVersion: 2,
    communityId: scope.communityId, residentId: scope.residentId, referenceHash: hash(normalizedPaymentReference),
    transactionId: transaction.id, createdAt: Timestamp.fromMillis(nowMs)});
  if (sharedBankGuardRef) tx.create(sharedBankGuardRef, {
    schemaVersion: 2, communityId: scope.communityId,
    bankCreditReference: bankCreditGuard?.bankCreditReference || normalizedPaymentReference,
    paymentId: bankCreditGuard?.paymentId || proofRef.id, transactionId: transaction.id,
    createdBy: uid, createdAt: Timestamp.fromMillis(nowMs),
  });
  // Always serialize settlements on the account, even when no excess is issued.
  const account = {...(history.account || ledger.buildResidentFinancialAccount({...scope, createdAt: nowMs})),
    availableCreditMinor: next.credits.availableCreditMinor, version: (history.account?.version || 0) + 1, updatedAt: nowMs};
  if (history.account) tx.update(history.accountRef, account); else tx.create(history.accountRef, account);
  for (const update of updates) {
    if (newBill && update.ref.path === newBill.ref.path) {
      tx.create(update.ref, {...newBill.data, ...update.value, paidAt: Timestamp.fromMillis(nowMs), updatedAt: stamp()});
    } else tx.update(update.ref, {...update.value, updatedAt: stamp()});
  }
  if (proofRef) tx.update(proofRef, {status: 'completed', transactionId: transaction.id, ...evidence,
    confirmedAmountMinor: record.confirmedAmountMinor,
    amountMismatch: record.amountMismatch,
    amountConfirmationMode: record.amountConfirmationMode,
    reviewedBy: uid, reviewedAt: stamp(), updatedAt: stamp()});
  tx.create(recordRef, record);
  tx.create(auditRef, auditEntry);
  return result;
}
async function verifyPaymentProofV2Core({db, bucket, auth, data, now = Date.now}) {
  input(data, ['paymentId', 'confirmedAmountMinor']); const paymentId = id(data.paymentId);
  const callerConfirmedAmount = Object.hasOwn(data, 'confirmedAmountMinor')
    ? amount(data.confirmedAmountMinor) : null;
  const proofRef = db.collection('paymentProofsV2').doc(paymentId);
  return db.runTransaction(async tx => {
    const proof = (await tx.get(proofRef)).data();
    if (!proof) fail('V2 proof was not found.', 'not-found');
    const context = proofContext(proof, paymentId);
    const {uid} = await requireOperationalAdmin(db, auth, proof.communityId, tx);
    const recordRef = db.collection('paymentSettlementsV2').doc(`settlement_v2_${hash(['proof', paymentId])}`);
    const existing = (await tx.get(recordRef)).data();
    if (existing) {
      check(proof.status === 'completed' && proof.transactionId === existing.transaction.id, 'proof_settlement_mismatch');
      const settledAmount = existing.confirmedAmountMinor ?? existing.transaction.amountMinor;
      if (callerConfirmedAmount != null) check(callerConfirmedAmount === settledAmount, 'idempotency_conflict');
      const request = existing.confirmedAmountMinor == null || existing.amountConfirmationMode === 'legacy_exact_balance_fallback'
        ? context
        : {...context, amountMinor: settledAmount, claimedAmountMinor: context.amountMinor,
          confirmedAmountMinor: settledAmount, amountConfirmationMode: existing.amountConfirmationMode || 'admin_confirmed'};
      return retrySettlement(db, tx, existing, request);
    }
    check(proof.status === 'pending', 'Only pending V2 proofs can be approved.');
    const flexible = proof.amountContractVersion === 2;
    check(!flexible || callerConfirmedAmount != null,
      'An Admin-confirmed received amount is required for flexible-amount proofs.');
    const confirmedAmountMinor = callerConfirmedAmount ?? context.amountMinor;
    const amountConfirmationMode = callerConfirmedAmount == null ? 'legacy_exact_balance_fallback' : 'admin_confirmed';
    const request = callerConfirmedAmount == null
      ? context
      : {...context, amountMinor: confirmedAmountMinor, claimedAmountMinor: context.amountMinor,
        confirmedAmountMinor, amountConfirmationMode};
    const scope = {communityId: proof.communityId, residentId: proof.residentId, currency: 'INR'};
    const history = await historyFor(db, tx, scope), nowMs = now();
    const billSnapshot = await tx.get(db.collection('bills').where('schemaVersion', '==', 2)
      .where('communityId', '==', scope.communityId).where('residentId', '==', scope.residentId)
      .limit(MAX_ACCOUNT_BILLS + 1));
    const billDocs = rootDocs(billSnapshot, 'bills');
    check(billDocs.length <= MAX_ACCOUNT_BILLS, 'account_liability_limit: too many bills for an atomic settlement');
    const entries = [];
    for (const doc of billDocs) {
      const entry = await liability(db, tx, doc, scope);
      entries.push(await verifyProjection(db, tx, entry, scope, history, nowMs));
    }
    check(entries.some(entry => entry.billId === proof.billId), 'The linked bill is no longer an eligible liability.');
    const evidence = await receiptEvidence(bucket, proof);
    return settle(db, tx, {scope, request, source: {sourceType: 'direct_upi_proof', sourceId: paymentId, sourceState: 'approved', method: 'upi'},
      entries, history, recordRef, uid, nowMs, proofRef, evidence, priorityBillId: proof.billId});
  });
}
// Only the separate Admin callable can settle a resident's evidence-free report.
// A claimed UPI callback, amount or timestamp alone is never a bank match.
async function verifyReportedDirectUpiV2Core({db, auth, data, now = Date.now}) {
  input(data, ['paymentId', 'bankCreditReference', 'bankCreditDate', 'confirmedAmountMinor', 'bankCreditConfirmed']);
  const paymentId = id(data.paymentId);
  const bankCreditReference = reference(data.bankCreditReference);
  check(bankCreditReference != null, 'A bank transaction reference is required.');
  const bankCreditDate = data.bankCreditDate;
  if (typeof bankCreditDate !== 'string' || !/^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/.test(bankCreditDate) ||
      Number.isNaN(Date.parse(`${bankCreditDate}T00:00:00Z`)) ||
      new Date(`${bankCreditDate}T00:00:00Z`).toISOString().slice(0, 10) !== bankCreditDate) {
    fail('A valid bank credit date (YYYY-MM-DD) is required.', 'invalid-argument');
  }
  if (data.bankCreditConfirmed !== true) fail('Admin must confirm bank statement credit.', 'invalid-argument');
  const confirmedAmountMinor = amount(data.confirmedAmountMinor);
  const proofRef = db.collection('paymentProofsV2').doc(paymentId);
  return db.runTransaction(async tx => {
    const proof = (await tx.get(proofRef)).data();
    if (!proof) fail('V2 payment report was not found.', 'not-found');
    check(proof.schemaVersion === 2 && proof.id === paymentId && proof.provider === 'direct_upi' &&
      proof.method === 'upi' && proof.verificationMode === 'manual' &&
      proof.evidenceType === 'bank_credit_report' && proof.status !== 'failed' &&
      ['pending', 'completed'].includes(proof.status) &&
      ['billId', 'communityId', 'residentId', 'submittedBillRevisionId'].every(key => validId(proof[key])) &&
      proof.userId === proof.residentId && proof.currency === 'INR' &&
      Number.isSafeInteger(proof.submittedAmountMinor) && proof.submittedAmountMinor > 0 &&
      proof.submittedAt instanceof Timestamp && proof.receiptPath == null,
      'invalid_v2_bank_report');
    const {uid} = await requireOperationalAdmin(db, auth, proof.communityId, tx);
    check(proof.amountContractVersion === 2 || confirmedAmountMinor === proof.submittedAmountMinor,
      'confirmed_amount_mismatch: the legacy payment claim requires the exact amount');
    const normalizedBankCredit = normalizedReference(bankCreditReference);
    const guardRef = db.collection('communityBankCreditGuardsV2')
      .doc(`bank_credit_v2_${hash([proof.communityId, normalizedBankCredit])}`);
    const recordRef = db.collection('paymentSettlementsV2').doc(`settlement_v2_${hash(['proof', paymentId])}`);
    const request = {paymentId, billId: proof.billId, communityId: proof.communityId,
      residentId: proof.residentId, amountMinor: confirmedAmountMinor,
      submittedBillRevisionId: proof.submittedBillRevisionId,
      submittedAt: proof.submittedAt.toMillis(), receiptPath: null,
      paymentReference: bankCreditReference, claimedAmountMinor: proof.submittedAmountMinor,
      confirmedAmountMinor, amountConfirmationMode: 'admin_bank_confirmed',
      bankCreditReference: normalizedBankCredit, bankCreditDate};
    const existing = (await tx.get(recordRef)).data();
    if (existing) {
      check(proof.status === 'completed' && proof.transactionId === existing.transaction.id,
        'proof_settlement_mismatch');
      check(existing.bankCreditReference === normalizedBankCredit && existing.bankCreditDate === bankCreditDate,
        'idempotency_conflict');
      const guard = (await tx.get(guardRef)).data();
      check(guard?.paymentId === paymentId && guard?.transactionId === existing.transaction.id &&
        guard?.communityId === proof.communityId && guard?.bankCreditReference === normalizedBankCredit,
        'bank_credit_guard_mismatch');
      return retrySettlement(db, tx, existing, request);
    }
    check(proof.status === 'pending', 'Only pending reports can be bank-verified.');
    const scope = {communityId: proof.communityId, residentId: proof.residentId, currency: 'INR'};
    const history = await historyFor(db, tx, scope), nowMs = now();
    const billSnapshot = await tx.get(db.collection('bills').where('schemaVersion', '==', 2)
      .where('communityId', '==', scope.communityId).where('residentId', '==', scope.residentId)
      .limit(MAX_ACCOUNT_BILLS + 1));
    const billDocs = rootDocs(billSnapshot, 'bills');
    check(billDocs.length <= MAX_ACCOUNT_BILLS, 'account_liability_limit: too many bills for an atomic settlement');
    const entries = [];
    for (const doc of billDocs) {
      const entry = await liability(db, tx, doc, scope);
      entries.push(await verifyProjection(db, tx, entry, scope, history, nowMs));
    }
    check(entries.some(entry => entry.billId === proof.billId), 'The linked bill is no longer an eligible liability.');
    // No receipt image is required; the Admin attests to this exact bank credit.
    // A distinct community-wide guard is reserved atomically before settlement.
    const evidence = {bankCreditReference: normalizedBankCredit, bankCreditDate,
      bankCreditConfirmedBy: uid, bankCreditConfirmedAt: Timestamp.fromMillis(nowMs)};
    return settle(db, tx, {scope, request,
      source: {sourceType: 'direct_upi_proof', sourceId: paymentId, sourceState: 'approved', method: 'upi'},
      entries, history, recordRef, uid, nowMs, proofRef, evidence,
      priorityBillId: proof.billId, bankCreditGuard: {ref: guardRef,
        bankCreditReference: normalizedBankCredit, paymentId}});
  });
}
async function rejectPaymentProofV2Core({db, auth, data}) {
  input(data, ['paymentId', 'rejectionReason']); const paymentId = id(data.paymentId);
  if (typeof data.rejectionReason !== 'string' || !data.rejectionReason.trim() || data.rejectionReason.trim().length > 1000) {
    fail('A rejection reason is required.', 'invalid-argument');
  }
  return db.runTransaction(async tx => {
    const ref = db.collection('paymentProofsV2').doc(paymentId), proof = (await tx.get(ref)).data();
    check(proof?.schemaVersion === 2 && validId(proof.communityId), 'V2 proof was not found.');
    const {uid} = await requireOperationalAdmin(db, auth, proof.communityId, tx);
    check(proof.status === 'pending', 'Only pending V2 proofs can be rejected.');
    createPaymentNotificationWrites(tx, db, 'payment_proof_rejected', paymentId, {
      communityId: proof.communityId,
      recipientUid: proof.residentId,
    }, Date.now());
    tx.update(ref, {status: 'failed', rejectionReason: data.rejectionReason.trim(), reviewedBy: uid, reviewedAt: stamp(), updatedAt: stamp()});
    return {success: true, paymentId};
  });
}
async function recordOfflinePaymentV2Core({db, auth, data, now = Date.now}) {
  input(data, ['communityId', 'residentId', 'amountMinor', 'paymentMethod', 'paymentReference', 'idempotencyKey']);
  const request = {communityId: id(data.communityId), residentId: id(data.residentId), amountMinor: amount(data.amountMinor),
    paymentMethod: data.paymentMethod, paymentReference: reference(data.paymentReference), idempotencyKey: id(data.idempotencyKey)};
  if (!Object.hasOwn(METHODS, request.paymentMethod)) fail('Choose cash, bank_transfer or cheque.', 'invalid-argument');
  const scope = {communityId: request.communityId, residentId: request.residentId, currency: 'INR'};
  // Key scope deliberately excludes method/resident/amount so changed terms
  // cannot accidentally turn a retry into another payment.
  const recordRef = db.collection('paymentSettlementsV2').doc(`settlement_v2_${hash(['offline', scope.communityId, request.idempotencyKey])}`);
  return db.runTransaction(async tx => {
    const {uid} = await requireOperationalAdmin(db, auth, scope.communityId, tx);
    const existing = (await tx.get(recordRef)).data();
    if (existing) return retrySettlement(db, tx, existing, request);
    const resident = (await tx.get(db.collection('users').doc(scope.residentId))).data();
    check(resident?.uid === scope.residentId && resident.role === 'resident', 'Invalid resident financial account.');
    const docs = rootDocs(await tx.get(db.collection('bills').where('schemaVersion', '==', 2)
      .where('communityId', '==', scope.communityId).where('residentId', '==', scope.residentId).limit(MAX_ACCOUNT_BILLS + 1)), 'bills');
    check(docs.length <= MAX_ACCOUNT_BILLS, 'account_liability_limit: too many bills for an atomic settlement');
    const history = await historyFor(db, tx, scope), nowMs = now(), entries = [];
    check(docs.length > 0 || history.account || resident.communityId === scope.communityId, 'Resident does not belong to this financial account.');
    for (const doc of docs) entries.push(await verifyProjection(db, tx, await liability(db, tx, doc, scope), scope, history, nowMs));
    return settle(db, tx, {scope, request, source: {sourceType: METHODS[request.paymentMethod], sourceId: recordRef.id,
      sourceState: 'received', method: request.paymentMethod}, entries, history, recordRef, uid, nowMs});
  });
}
// Internal reuse by Additional Bill issuance; never registered as callables.
module.exports = {normalizedReference, settle, retrySettlement, historyFor, liability, verifyProjection, preparePaymentProofV2Core, reportDirectUpiPaymentV2Core, verifyPaymentProofV2Core, verifyReportedDirectUpiV2Core, rejectPaymentProofV2Core, recordOfflinePaymentV2Core, MAX_ALLOCATIONS};

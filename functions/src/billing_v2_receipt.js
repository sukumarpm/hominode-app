// Resident-facing, read-only receipt projection over immutable Billing V2
// settlement and ledger records. This module never creates financial records.
const {RegistrationError, verifiedPhoneAuth} = require('./register_resident');
const ledger = require('./billing_v2_ledger');

const MAX_EVENTS = 2000;
const METHODS = new Set(['upi', 'cash', 'bank_transfer', 'cheque']);
const fail = (reason, code = 'failed-precondition') => {
  throw new RegistrationError(code, `resident_billing_v2_receipt_${reason}`);
};
const check = (condition, reason, code) => {if (!condition) fail(reason, code);};

function validId(value) {
  return typeof value === 'string' && value.length > 0 && value === value.trim() &&
    Buffer.byteLength(value, 'utf8') <= 128 && !/[\/\u0000-\u001f\u007f]/.test(value) &&
    !['.', '..'].includes(value) && !/^__.*__$/.test(value) && Buffer.from(value).toString() === value;
}

function parseRequest(auth, data) {
  const identity = verifiedPhoneAuth(auth);
  check(data && typeof data === 'object' && !Array.isArray(data) &&
    Object.keys(data).length === 1 && Object.keys(data)[0] === 'transactionId' &&
    validId(data.transactionId), 'invalid_request', 'invalid-argument');
  return {callerId: identity.uid, transactionId: data.transactionId};
}

function rootRows(snapshot, collection) {
  return snapshot.docs.filter(doc => doc.ref.path === `${collection}/${doc.id}`);
}

function assertScope(value, scope) {
  check(value?.schemaVersion === 2 && value.communityId === scope.communityId &&
    value.residentId === scope.residentId && value.currency === 'INR', 'invalid_financial_history');
}

function timestampMillis(value) {
  const millis = value && typeof value.toMillis === 'function' ? value.toMillis() : null;
  check(Number.isSafeInteger(millis) && millis >= 0 && millis <= 8640000000000000,
    'invalid_financial_history');
  return millis;
}

async function readAdjustments(db, transaction, scope, settlement) {
  const {allocationsSnapshot, creditSnapshot} = await db.runTransaction(async tx => {
    const allocationsQuery = db.collection('paymentAllocations')
      .where('transactionId', '==', transaction.id).limit(MAX_EVENTS + 1);
    const creditQuery = db.collection('residentCreditEntries')
      .where('transactionId', '==', transaction.id).limit(MAX_EVENTS + 1);
    const [allocations, credits] = await Promise.all([tx.get(allocationsQuery), tx.get(creditQuery)]);
    return {allocationsSnapshot: allocations, creditSnapshot: credits};
  });
  const allocations = rootRows(allocationsSnapshot, 'paymentAllocations');
  const credits = rootRows(creditSnapshot, 'residentCreditEntries');
  check(allocations.length <= MAX_EVENTS && credits.length <= MAX_EVENTS, 'financial_history_limit');
  // A receipt requires the original settlement's immutable ledger writes,
  // not merely a settlement snapshot or a mutable bill's paid flag.
  for (const [expected, saved] of [[settlement.allocationEvents, allocations],
    [settlement.creditEntries, credits]]) {
    const stored = new Map(saved.map(doc => [doc.id, doc.data()]));
    for (const event of expected) {
      check(stored.has(event.id), 'invalid_financial_history');
      try { ledger.assertImmutableRetry(stored.get(event.id), event); }
      catch (_) { fail('invalid_financial_history'); }
    }
  }
  const laterReversals = [];
  const laterCredits = [];
  for (const doc of allocations) {
    const event = doc.data();
    assertScope(event, scope);
    try { ledger.assertImmutableRetry(event, ledger.buildAllocationEvent(event)); }
    catch (_) { fail('invalid_financial_history'); }
    check(event.transactionId === transaction.id, 'invalid_financial_history');
    if (event.eventType === 'reversal') laterReversals.push(event);
  }
  try {
    ledger.summarizeAllocations({...scope, transactions: [transaction],
      events: [...settlement.allocationEvents, ...allocations.map(doc => doc.data())]});
  } catch (_) { fail('invalid_financial_history'); }
  for (const doc of credits) {
    const event = doc.data();
    assertScope(event, scope);
    try { ledger.assertImmutableRetry(event, ledger.buildCreditEntry(event)); }
    catch (_) { fail('invalid_financial_history'); }
    check(event.transactionId === transaction.id, 'invalid_financial_history');
    if (event.sourceType === 'bill_revision' && event.eventType === 'issued') laterCredits.push(event);
  }
  try {
    ledger.summarizeCreditEntries({...scope,
      entries: [...settlement.creditEntries, ...credits.map(doc => doc.data())]});
  } catch (_) { fail('invalid_financial_history'); }
  return {
    reversedAllocationMinor: sum(laterReversals.map(event => event.amountMinor)),
    revisionCreditIssuedMinor: sum(laterCredits.map(event => event.amountMinor)),
  };
}

function sum(values) {
  let total = 0n;
  for (const value of values) {
    check(Number.isSafeInteger(value) && value >= 0, 'invalid_financial_history');
    total += BigInt(value);
  }
  check(total <= BigInt(Number.MAX_SAFE_INTEGER), 'invalid_financial_history');
  return Number(total);
}

async function getResidentBillingV2ReceiptCore({db, auth, data}) {
  const input = parseRequest(auth, data);
  const [userSnapshot, adminSnapshot] = await Promise.all([
    db.collection('users').doc(input.callerId).get(),
    db.collection('admins').doc(input.callerId).get(),
  ]);
  const resident = userSnapshot.data();
  const residentAuthorized = userSnapshot.exists && resident?.uid === input.callerId && resident.role === 'resident' &&
    resident.isActive === true && resident.approvalStatus === 'approved' && resident.status === 'active' &&
    (resident.occupancyStatus == null || resident.occupancyStatus === 'current') && validId(resident.communityId);
  const admin = adminSnapshot.data();
  const activeAdmin = adminSnapshot.exists && admin?.uid === input.callerId && admin.role === 'admin' &&
    admin.isActive === true && Array.isArray(admin.authorizedCommunityIds);
  check(residentAuthorized || activeAdmin, 'resident_unavailable', 'permission-denied');

  const matches = await db.collection('paymentSettlementsV2').where('transaction.id', '==', input.transactionId)
    .limit(2).get();
  const settlementDocs = rootRows(matches, 'paymentSettlementsV2');
  check(settlementDocs.length === 1, 'settlement_not_found', 'not-found');
  const settlementDoc = settlementDocs[0];
  const settlement = settlementDoc.data();
  check(settlement?.schemaVersion === 2 && settlement.transaction?.id === input.transactionId,
    'invalid_settlement');
  const transaction = settlement.transaction;
  const scope = {communityId: transaction.communityId, residentId: transaction.residentId, currency: 'INR'};
  // Residents retain owner-only access. Only active, assigned Community Admins
  // may retrieve another resident's receipt; Super Admin profiles do not qualify.
  check((residentAuthorized && resident.communityId === scope.communityId && input.callerId === scope.residentId) ||
    (activeAdmin && admin.authorizedCommunityIds.includes(scope.communityId)), 'receipt_unavailable', 'permission-denied');
  check(validId(scope.communityId) && validId(scope.residentId), 'invalid_settlement');
  const communitySnapshot = await db.collection('communities').doc(scope.communityId).get();
  const community = communitySnapshot.data();
  check(communitySnapshot.exists && community?.isActive === true, 'community_unavailable', 'permission-denied');
  assertScope(transaction, scope);
  check(METHODS.has(transaction.method) && Number.isSafeInteger(transaction.amountMinor) &&
    transaction.amountMinor > 0 && Number.isSafeInteger(transaction.receivedAt) && transaction.receivedAt >= 0,
  'invalid_settlement');

  // A V2 settlement is the only source for an official receipt. Proof-backed
  // settlements additionally require the authoritative proof to remain completed.
  let historicalVerifiedAt = null;
  if (transaction.sourceType === 'direct_upi_proof') {
    const proofSnapshot = await db.collection('paymentProofsV2').doc(transaction.sourceId).get();
    const proof = proofSnapshot.data();
    check(proofSnapshot.exists && proof.schemaVersion === 2 && proof.status === 'completed' &&
      proof.transactionId === transaction.id && proof.residentId === scope.residentId &&
      proof.communityId === scope.communityId, 'proof_not_settled');
    const historical = ['claimedAmountMinor', 'confirmedAmountMinor', 'amountMismatch',
      'amountConfirmationMode', 'reviewedBy', 'reviewedAt', 'referenceReviewRequired']
      .every(key => !Object.hasOwn(settlement, key)) &&
      ['confirmedAmountMinor', 'amountMismatch', 'amountConfirmationMode', 'amountContractVersion']
        .every(key => !Object.hasOwn(proof, key));
    if (historical) {
      // The original exact-amount verifier persisted these authoritative records
      // before confirmation metadata existed. Never extend this to flexible or
      // partially populated newer confirmations, or infer payment from a proof.
      check(transaction.sourceState === 'approved' && transaction.method === 'upi' &&
        Number.isSafeInteger(proof.submittedAmountMinor) && proof.submittedAmountMinor > 0 &&
        proof.submittedAmountMinor === transaction.amountMinor &&
        validId(settlement.createdBy) && proof.reviewedBy === settlement.createdBy &&
        settlement.result?.success === true && settlement.result.transactionId === transaction.id &&
        timestampMillis(settlement.createdAt) === transaction.createdAt, 'proof_not_settled');
      historicalVerifiedAt = timestampMillis(proof.reviewedAt);
    } else {
      check(Number.isSafeInteger(settlement.claimedAmountMinor) && settlement.claimedAmountMinor > 0 &&
        Number.isSafeInteger(settlement.confirmedAmountMinor) && settlement.confirmedAmountMinor > 0 &&
        settlement.confirmedAmountMinor === transaction.amountMinor &&
        typeof settlement.amountMismatch === 'boolean' &&
        settlement.amountMismatch === (settlement.claimedAmountMinor !== settlement.confirmedAmountMinor) &&
        proof.submittedAmountMinor === settlement.claimedAmountMinor &&
        proof.confirmedAmountMinor === settlement.confirmedAmountMinor &&
        proof.amountMismatch === settlement.amountMismatch, 'proof_not_settled');
    }
  } else if (transaction.sourceType === 'admin_verified_upi') {
    const verification = settlement.facilityVerification;
    check(transaction.method === 'upi' && transaction.sourceState === 'approved' &&
      transaction.sourceId === settlementDoc.id && validId(settlement.createdBy) &&
      verification?.paymentReceived === true && verification.paymentMethod === 'upi' &&
      verification.verifiedBy === settlement.createdBy && validId(verification.bookingId) && validId(verification.billId) &&
      verification.verifiedAtMs === timestampMillis(settlement.createdAt) &&
      verification.receivedAtMs === transaction.receivedAt && typeof transaction.reference === 'string' && !!transaction.reference,
    'invalid_settlement');
    const booking = (await db.collection('bookings').doc(verification.bookingId).get()).data();
    check(booking?.facilityFinancialVersion === 1 && booking.communityId === scope.communityId &&
      booking.userId === scope.residentId && booking.paymentStatus === 'paid' &&
      booking.facilityBillId === verification.billId && booking.facilitySettlementId === settlementDoc.id &&
      booking.facilityTransactionId === transaction.id && booking.amountMinor === transaction.amountMinor,
    'invalid_settlement');
    check(settlement.allocationEvents?.length === 1 && settlement.allocationEvents[0].billId === verification.billId &&
      settlement.allocationEvents[0].amountMinor === transaction.amountMinor, 'invalid_settlement');
  } else {
    check(['admin_cash', 'bank_transfer', 'cheque'].includes(transaction.sourceType), 'invalid_settlement');
  }

  const transactionSnapshot = await db.collection('paymentTransactions').doc(transaction.id).get();
  check(transactionSnapshot.exists, 'invalid_settlement');
  try { ledger.assertImmutableRetry(transactionSnapshot.data(), transaction); }
  catch (_) { fail('invalid_settlement'); }

  check(Array.isArray(settlement.allocationEvents) && Array.isArray(settlement.creditEntries),
    'invalid_settlement');
  check(settlement.allocationEvents.every(event => event.eventType === 'allocation' &&
    event.transactionId === transaction.id), 'invalid_settlement');
  check(settlement.creditEntries.every(event => event.eventType === 'issued' &&
    event.sourceType === 'payment_excess' && event.sourceId === transaction.id &&
    event.transactionId === transaction.id && event.billId == null), 'invalid_settlement');
  const allocationSummary = ledger.summarizeAllocations({...scope, transactions: [transaction],
    events: settlement.allocationEvents});
  const allocations = settlement.allocationEvents.filter(event => event.eventType === 'allocation')
    .map(event => ({billId: event.billId, amountMinor: event.amountMinor,
      allocatedAt: event.createdAt}));
  const allocatedMinor = sum(allocations.map(item => item.amountMinor));
  const creditSummary = ledger.summarizeCreditEntries({...scope, entries: settlement.creditEntries});
  const excessCreditMinor = creditSummary.availableCreditMinor;
  const confirmedAmountMinor = settlement.confirmedAmountMinor ?? transaction.amountMinor;
  check(Number.isSafeInteger(confirmedAmountMinor) && confirmedAmountMinor > 0 &&
    confirmedAmountMinor === transaction.amountMinor &&
    BigInt(allocatedMinor) + BigInt(excessCreditMinor) === BigInt(confirmedAmountMinor),
  'settlement_reconciliation_failed');
  // Run the complete event validator even for transactions with no allocation.
  check(Object.values(allocationSummary.paidByBill).reduce((total, value) => total + value, 0) === allocatedMinor,
    'settlement_reconciliation_failed');

  const proofBacked = transaction.sourceType === 'direct_upi_proof';
  const verifiedAt = proofBacked ? (historicalVerifiedAt ?? timestampMillis(settlement.reviewedAt))
    : timestampMillis(settlement.createdAt);
  const communityNameValue = community.name ?? community.displayName ?? community.communityName;
  const communityName = typeof communityNameValue === 'string' && communityNameValue.trim()
    ? communityNameValue.trim() : null;
  const laterAdjustments = await readAdjustments(db, transaction, scope, settlement);
  return {
    success: true,
    schemaVersion: 1,
    receiptId: `HOMINODE-V2-${transaction.id}`,
    transactionId: transaction.id,
    community: {communityId: scope.communityId, name: communityName,
      address: typeof community.address === 'string' ? community.address : null},
    currency: 'INR',
    method: transaction.method,
    paymentReference: typeof transaction.reference === 'string' ? transaction.reference : null,
    receivedAt: transaction.receivedAt,
    moneyReceivedMinor: confirmedAmountMinor,
    confirmedAmountMinor,
    claimedAmountMinor: Number.isSafeInteger(settlement.claimedAmountMinor)
      ? settlement.claimedAmountMinor : null,
    amountMismatch: typeof settlement.amountMismatch === 'boolean' ? settlement.amountMismatch : null,
    confirmation: {status: 'verified', verifiedAt,
      verifiedBy: proofBacked ? 'Community Admin' : 'Recorded by Community Admin'},
    allocations,
    allocatedAmountMinor: allocatedMinor,
    excessCreditMinor,
    reconciliation: {confirmedAmountMinor, allocatedAmountMinor: allocatedMinor, excessCreditMinor},
    accountingBasis: {amountsAreMinorUnits: true, allocationsAreFromThisPayment: true,
      existingCreditApplicationsExcluded: true},
    snapshot: 'original_settlement',
    laterAdjustments,
  };
}

module.exports = {getResidentBillingV2ReceiptCore};

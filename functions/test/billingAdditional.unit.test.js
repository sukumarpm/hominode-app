const test = require('node:test');
const assert = require('node:assert/strict');
const {sosStore} = require('./helpers/sos_store');
const {createAdditionalBillCore, additionalBillId} = require('../src/billing_additional');
const {invoiceCounterId} = require('../src/invoice_numbering');
const auth = {uid: 'a', token: {phone_number: '+639171234567', firebase: {sign_in_provider: 'phone'}}};
const line = (lineId, code, amountMinor, label) => ({lineId, code, amountMinor,
  ...(label == null ? {} : {label})});
const request = {communityId: 'C', flatId: 'f1', billingPeriod: '2030-01',
  dueDate: '2030-01-25', idempotencyKey: 'bill-operation-0001',
  reason: 'Additional maintenance correction', chargeLines: [line('maint', 'maintenance', 20000)]};
function fixture() {
  const db = sosStore();
  const set = (path, value) => db.values.set(path, value);
  const patch = (path, value) => set(path, {...db.values.get(path), ...value});
  set('admins/a', {uid: 'a', role: 'admin', isActive: true, authorizedCommunityIds: ['C']});
  set('communities/C', {isActive: true, name: 'Community', timeZone: 'Asia/Manila', communityCode: 'HOM'});
  set('communityInvoiceCodes/HOM', {schemaVersion: 1, communityId: 'C', communityCode: 'HOM'});
  set('buildings/b', {communityId: 'C'});
  set('flats/f1', {communityId: 'C', buildingId: 'b', status: 'occupied',
    residentUserId: 'r1', flatLabel: 'A-101'});
  set('users/r1', {uid: 'r1', role: 'resident', communityId: 'C', buildingId: 'b',
    flatId: 'f1', isActive: true, approvalStatus: 'approved', status: 'active', name: 'Resident One'});
  return {db, set, patch, run: extra => createAdditionalBillCore({db, auth, data: {...request, ...extra}})};
}
const bills = db => [...db.values.entries()].filter(([path]) => /^bills\/[^/]+$/.test(path));

test('additional bill uses standard category and does not change existing paid maintenance', async () => {
  const f = fixture();
  f.set('bills/old-maintenance', {communityId: 'C', flatId: 'f1', billingPeriod: '2030-01',
    billingKind: 'recurring', amount: 1800, status: 'paid'});
  const original = f.db.values.get('bills/old-maintenance');
  const result = await f.run();
  assert.equal(result.created, true);
  assert.equal(f.db.values.get(`bills/${result.billId}`).amount, 200);
  assert.equal(f.db.values.get(`bills/${result.billId}`).chargeBreakdown.Maintenance, 200);
  assert.deepEqual(f.db.values.get('bills/old-maintenance'), original);
});

test('same submission retries and concurrent calls create only one additional bill', async () => {
  const f = fixture();
  const results = await Promise.all([f.run(), f.run(), f.run()]);
  assert.equal(results.filter(result => result.created).length, 1);
  assert.equal(results.filter(result => result.existing).length, 2);
  assert.equal(bills(f.db).length, 1);
  assert.equal(results[0].billId, additionalBillId('C', request.idempotencyKey));
});

test('Additional Bill numbering is sequential, retry-stable and rollback-safe', async () => {
  const f = fixture();
  const first = await f.run();
  const second = await f.run({idempotencyKey: 'bill-operation-0002'});
  assert.equal(first.invoiceNumber, 'HN-C-2030-000001');
  assert.equal(second.invoiceNumber, 'HN-C-2030-000002');
  assert.equal(f.db.values.get(`bills/${first.billId}`).invoiceNumber, first.invoiceNumber);
  assert.equal(f.db.values.get(`bills/${first.billId}/revisions/revision_1`).invoiceNumber, first.invoiceNumber);

  const retry = await f.run();
  assert.equal(retry.existing, true);
  assert.equal(retry.invoiceNumber, first.invoiceNumber);
  assert.equal(f.db.values.get(`invoiceCounters/${invoiceCounterId('C', 2030)}`).lastSequence, 2);

  const missing = fixture();
  missing.patch('communities/C', {communityCode: null});
  missing.db.values.delete('communityInvoiceCodes/HOM');
  assert.equal((await missing.run()).invoiceNumber, 'HN-C-2030-000001');
  assert.equal(missing.db.values.get('communities/C').communityCode, null);
  assert.equal(missing.db.values.has('communityInvoiceCodes/HOM'), false);

  const inconsistent = fixture();
  inconsistent.set(`invoiceCounters/${invoiceCounterId('C', 2030)}`, {
    communityId: 'OTHER', year: 2030, lastSequence: 1,
  });
  await assert.rejects(inconsistent.run(), {code: 'failed-precondition'});
  assert.equal(bills(inconsistent.db).length, 0);
});

test('historical Additional Bill without invoiceNumber remains accessible', async () => {
  const f = fixture();
  const first = await f.run();
  const billPath = `bills/${first.billId}`;
  const bill = {...f.db.values.get(billPath)};
  delete bill.invoiceNumber;
  f.db.values.set(billPath, bill);
  const revisionPath = `${billPath}/revisions/revision_1`;
  const revision = {...f.db.values.get(revisionPath)};
  delete revision.invoiceNumber;
  f.db.values.set(revisionPath, revision);

  const retry = await f.run();
  assert.equal(retry.existing, true);
  assert.equal(retry.invoiceNumber, undefined);
  assert.equal(f.db.values.get(billPath).invoiceNumber, undefined);
});

test('a new intentional operation can issue another charge for the same month/category', async () => {
  const f = fixture();
  const first = await f.run();
  const second = await f.run({idempotencyKey: 'bill-operation-0002',
    reason: 'Separate maintenance charge'});
  assert.notEqual(first.billId, second.billId);
  assert.equal(second.created, true);
  assert.equal(bills(f.db).length, 2);
});

test('reusing a request key with changed details is rejected without creating another bill', async () => {
  const f = fixture(); await f.run();
  await assert.rejects(f.run({chargeLines: [line('maint', 'maintenance', 25000)]}),
    {code: 'already-exists'});
  assert.equal(bills(f.db).length, 1);
});

test('a retry returns the committed bill after occupant changes without generating another', async () => {
  const f = fixture(); const original = await f.run();
  f.patch('flats/f1', {status: 'vacant', residentUserId: null});
  const retry = await f.run();
  assert.equal(retry.existing, true); assert.equal(retry.billId, original.billId);
  assert.equal(bills(f.db).length, 1);
});

test('multiple supported charge categories and custom descriptions are retained', async () => {
  const f = fixture();
  const result = await f.run({chargeLines: [line('water', 'water', 35000),
    line('park', 'parking', 50000), line('other', 'custom', 1234, 'Extra generator charge')]});
  const bill = f.db.values.get(`bills/${result.billId}`);
  assert.equal(bill.amount, 862.34);
  assert.deepEqual(bill.chargeBreakdown, {Water: 350, Parking: 500, 'Extra generator charge': 12.34});
});

for (const [name, changes] of [
  ['vacant flat', {flat: {status: 'vacant'}}],
  ['ambiguous occupant', {flat: {residentUid: 'other'}}],
  ['inactive resident', {resident: {isActive: false}}],
  ['unapproved resident', {resident: {approvalStatus: 'pending'}}],
  ['wrong community', {flat: {communityId: 'OTHER'}}],
]) test(`rejects ${name} without creating a bill`, async () => {
  const f = fixture();
  if (changes.flat) f.patch('flats/f1', changes.flat);
  if (changes.resident) f.patch('users/r1', changes.resident);
  await assert.rejects(f.run(), {code: 'failed-precondition'});
  assert.equal(bills(f.db).length, 0);
});

test('rejects unauthorized admin, invalid date, and empty/zero-valued charges', async () => {
  for (const patch of [
    {idempotencyKey: 'x'}, {dueDate: '2030-02-31'},
    {chargeLines: [line('maint', 'maintenance', 0)]}, {reason: ''},
  ]) {
    const f = fixture(); await assert.rejects(f.run(patch));
    assert.equal(bills(f.db).length, 0);
  }
  const f = fixture(); f.patch('admins/a', {authorizedCommunityIds: ['OTHER']});
  await assert.rejects(f.run(), {code: 'permission-denied'});
  assert.equal(bills(f.db).length, 0);
});


// Offline V2 compatibility regression tests: no emulators or live Firebase.
const {preparePaymentProofV2Core, recordOfflinePaymentV2Core} = require('../src/payment_v2');
const {createMonthlyBillingBatchV2Core, monthlyBillIdV2} = require('../src/billing_batch');
const {recordManualPaymentCore} = require('../src/payment_verification');
const fixedNow = () => Date.parse('2030-01-15T00:00:00Z');

test('Additional Bill is a V2 liability with immutable revision, payable through V2 offline path', async () => {
  const f = fixture();
  const created = await f.run();
  const bill = f.db.values.get(`bills/${created.billId}`);
  assert.equal(bill.billingKind, 'ad_hoc');
  assert.equal(bill.schemaVersion, 2);
  assert.equal(bill.amountMinor, 20000);
  assert.equal(bill.outstandingAmountMinor, 20000);
  assert.equal(f.db.values.get(`bills/${created.billId}/revisions/revision_1`).amountMinor, 20000);
  await assert.rejects(recordManualPaymentCore({db: f.db, auth,
    data: {billId: created.billId, paymentMethod: 'cash'}}), /V2 payment verification/);
  const payment = await recordOfflinePaymentV2Core({db: f.db, auth, now: fixedNow,
    data: {communityId: 'C', residentId: 'r1', amountMinor: 20000,
      paymentMethod: 'cash', idempotencyKey: 'pay-additional-0001'}});
  assert.equal(payment.success, true);
  assert.equal(f.db.values.get(`bills/${created.billId}`).status, 'paid');
  const retry = await recordOfflinePaymentV2Core({db: f.db, auth, now: fixedNow,
    data: {communityId: 'C', residentId: 'r1', amountMinor: 20000,
      paymentMethod: 'cash', idempotencyKey: 'pay-additional-0001'}});
  assert.equal(retry.alreadyCompleted, true);
  assert.equal([...f.db.values.keys()].filter(key => key.startsWith('paymentTransactions/')).length, 1);
});

test('V2 Direct UPI proof preparation accepts an Additional Bill and rejects tampered revision', async () => {
  const f = fixture();
  const created = await f.run();
  const data = {billId: created.billId, submittedAmountMinor: 20000,
    submittedBillRevisionId: 'revision_1', idempotencyKey: 'additional-upi-test',
    receiptExtension: 'jpg'};
  const proof = await preparePaymentProofV2Core({db: f.db, auth: {uid: 'r1'}, now: fixedNow, data});
  assert.equal(proof.status, 'pending');
  const second = fixture();
  const other = await second.run();
  const revisionPath = `bills/${other.billId}/revisions/revision_1`;
  second.patch(revisionPath, {amountMinor: 19999});
  await assert.rejects(preparePaymentProofV2Core({db: second.db, auth: {uid: 'r1'}, now: fixedNow,
    data: {...data, billId: other.billId}}), /additional_bill_revision_mismatch/);
});

test('Recurring V2 and Additional Bill coexist and both settle independently', async () => {
  const f = fixture();
  await createMonthlyBillingBatchV2Core({db: f.db, auth, now: fixedNow,
    data: {communityId: 'C', scope: 'community', billingPeriod: '2030-01',
      idempotencyKey: 'regular-monthly-0001', dueDate: '2030-01-25',
      chargeLines: [{lineId: 'maintenance-base', code: 'maintenance', amountMinor: 180000}]}});
  const recurringId = monthlyBillIdV2('C', 'f1', '2030-01');
  const created = await f.run();
  assert.equal(f.db.values.get(`bills/${recurringId}`).amountMinor, 180000);
  assert.equal(f.db.values.get(`bills/${created.billId}`).amountMinor, 20000);
  await recordOfflinePaymentV2Core({db: f.db, auth, now: fixedNow,
    data: {communityId: 'C', residentId: 'r1', amountMinor: 200000,
      paymentMethod: 'cash', idempotencyKey: 'pay-both-0001'}});
  assert.equal(f.db.values.get(`bills/${recurringId}`).status, 'paid');
  assert.equal(f.db.values.get(`bills/${created.billId}`).status, 'paid');
});


// Phase 2D: safe credit handling, account contention fence, and bank-verified UPI.
const {buildResidentFinancialAccount, buildCreditEntry} = require('../src/billing_v2_ledger');
const {reportDirectUpiPaymentV2Core, verifyReportedDirectUpiV2Core} = require('../src/payment_v2');

test('Additional Bill issues with zero available credit and fences the resident account', async () => {
  const f = fixture();
  const result = await f.run();
  const accountId = require('../src/billing_v2_ledger').residentFinancialAccountId({
    communityId: 'C', residentId: 'r1', currency: 'INR'});
  const account = f.db.values.get(`residentFinancialAccounts/${accountId}`);
  assert.equal(account.availableCreditMinor, 0);
  assert.equal(account.version, 0);
  const second = await f.run({idempotencyKey: 'bill-operation-0020'});
  assert.equal(second.created, true);
  assert.equal(f.db.values.get(`residentFinancialAccounts/${accountId}`).version, 1);
  const retry = await f.run({idempotencyKey: 'bill-operation-0020'});
  assert.equal(retry.existing, true);
  assert.equal(f.db.values.get(`residentFinancialAccounts/${accountId}`).version, 1);
  assert.equal(bills(f.db).length, 2);
  assert.equal(result.created, true);
});

test('available resident credit applies exactly once to new Additional Bill', async () => {
  const f = fixture();
  const scope = {communityId: 'C', residentId: 'r1', currency: 'INR'};
  const account = buildResidentFinancialAccount({...scope, createdAt: fixedNow()});
  f.set(`residentFinancialAccounts/${account.id}`, {...account, availableCreditMinor: 10000, version: 2});
  const credit = buildCreditEntry({...scope, eventType: 'issued', sourceType: 'payment_excess',
    sourceId: 'payment-1', transactionId: 'payment-1', amountMinor: 10000, createdAt: fixedNow()});
  f.set(`residentCreditEntries/${credit.id}`, credit);
  const created = await f.run();
  const bill = f.db.values.get(`bills/${created.billId}`);
  assert.equal(bill.amountMinor, 20000);
  assert.equal(bill.creditAppliedMinor, 10000);
  assert.equal(bill.outstandingAmountMinor, 10000);
  assert.equal(bill.status, 'partially_paid');
  assert.equal(f.db.values.get(`residentFinancialAccounts/${account.id}`).availableCreditMinor, 0);
  assert.equal(f.db.values.get(`residentFinancialAccounts/${account.id}`).version, 3);
  const retry = await f.run();
  assert.equal(retry.existing, true);
  assert.equal(f.db.values.get(`residentFinancialAccounts/${account.id}`).version, 3);
  assert.equal([...f.db.values.keys()].filter(p => /^residentCreditEntries\/[^/]+$/.test(p)).length, 2);
});

test('inconsistent account credit and history fail closed without any bill writes', async () => {
  const f = fixture();
  const scope = {communityId: 'C', residentId: 'r1', currency: 'INR'};
  const account = buildResidentFinancialAccount({...scope, createdAt: fixedNow()});
  f.set(`residentFinancialAccounts/${account.id}`, {...account, availableCreditMinor: 10000, version: 3});
  await assert.rejects(f.run(), /account_projection_mismatch/);
  assert.equal(bills(f.db).length, 0);
});

test('bank-confirmed partial Direct UPI settles Additional Bill once then remaining balance independently', async () => {
  const f = fixture();
  const created = await f.run();
  const report = await reportDirectUpiPaymentV2Core({db: f.db, auth: {uid: 'r1'},
    now: fixedNow, data: {billId: created.billId, submittedAmountMinor: 20000,
      submittedBillRevisionId: 'revision_1', idempotencyKey: 'upi-partial-add-1',
      amountContractVersion: 2}});
  assert.equal(report.status, 'pending');
  assert.equal(f.db.values.get(`bills/${created.billId}`).outstandingAmountMinor, 20000);
  const approval = {paymentId: report.paymentId, bankCreditReference: 'BANK-ADD-UTR-1',
    bankCreditDate: '2030-01-15', confirmedAmountMinor: 10000, bankCreditConfirmed: true};
  const settled = await verifyReportedDirectUpiV2Core({db: f.db, auth, now: fixedNow, data: approval});
  assert.equal(settled.success, true);
  assert.equal(f.db.values.get(`bills/${created.billId}`).outstandingAmountMinor, 10000);
  assert.equal(f.db.values.get(`bills/${created.billId}`).status, 'partially_paid');
  const retry = await verifyReportedDirectUpiV2Core({db: f.db, auth, now: fixedNow, data: approval});
  assert.equal(retry.alreadyCompleted, true);
  assert.equal(retry.transactionId, settled.transactionId);
  await assert.rejects(verifyReportedDirectUpiV2Core({db: f.db, auth, now: fixedNow,
    data: {...approval, confirmedAmountMinor: 11000}}), /idempotency_conflict/);
  await recordOfflinePaymentV2Core({db: f.db, auth, now: fixedNow,
    data: {communityId: 'C', residentId: 'r1', amountMinor: 10000,
      paymentMethod: 'cash', idempotencyKey: 'additional-remainder-1'}});
  assert.equal(f.db.values.get(`bills/${created.billId}`).status, 'paid');
  assert.equal(f.db.values.get(`bills/${created.billId}`).outstandingAmountMinor, 0);
  assert.equal([...f.db.values.keys()].filter(p => /^paymentTransactions\/[^/]+$/.test(p)).length, 2);
});

// Phase 2E: credit applies oldest-first and issuance must be safe against
// simultaneous settlement, without requiring Firebase emulators.
test('existing older liability receives credit before later Additional Bill', async () => {
  const f = fixture();
  const first = await f.run();
  const scope = {communityId: 'C', residentId: 'r1', currency: 'INR'};
  const account = buildResidentFinancialAccount({...scope, createdAt: fixedNow()});
  // First additional creation already made an account; preserve its version.
  const current = f.db.values.get(`residentFinancialAccounts/${account.id}`);
  const credit = buildCreditEntry({...scope, eventType: 'issued', sourceType: 'payment_excess',
    sourceId: 'payment-older', transactionId: 'payment-older', amountMinor: 10000,
    createdAt: fixedNow()});
  f.set(`residentCreditEntries/${credit.id}`, credit);
  f.patch(`residentFinancialAccounts/${account.id}`,
    {availableCreditMinor: 10000, version: current.version + 1});
  const second = await f.run({idempotencyKey: 'bill-operation-0042'});
  assert.equal(f.db.values.get(`bills/${first.billId}`).creditAppliedMinor, 10000);
  assert.equal(f.db.values.get(`bills/${first.billId}`).outstandingAmountMinor, 10000);
  assert.equal(f.db.values.get(`bills/${second.billId}`).creditAppliedMinor, 0);
  assert.equal(f.db.values.get(`bills/${second.billId}`).outstandingAmountMinor, 20000);
  assert.equal(f.db.values.get(`residentFinancialAccounts/${account.id}`).availableCreditMinor, 0);
});

test('Additional Bill rejects past dates in community timezone without creating bills', async () => {
  const f = fixture();
  await assert.rejects(createAdditionalBillCore({db: f.db, auth, now: fixedNow,
    data: {...request, dueDate: '2030-01-14'}}), /community-local current date/);
  assert.equal(bills(f.db).length, 0);
  const valid = await createAdditionalBillCore({db: f.db, auth, now: fixedNow,
    data: {...request, dueDate: '2030-01-15'}});
  assert.equal(valid.created, true);
});

test('simultaneous Additional Bill issuance and offline settlement leave consistent balances', async () => {
  const f = fixture();
  const first = await f.run();
  const next = f.run({idempotencyKey: 'bill-operation-0050'});
  const paid = recordOfflinePaymentV2Core({db: f.db, auth, now: fixedNow,
    data: {communityId: 'C', residentId: 'r1', amountMinor: 20000,
      paymentMethod: 'cash', idempotencyKey: 'offline-concurrency-1'}});
  await Promise.all([next, paid]);
  const firstBill = f.db.values.get(`bills/${first.billId}`);
  const secondBill = f.db.values.get(`bills/${additionalBillId('C', 'bill-operation-0050')}`);
  const totalPaid = firstBill.paidAmountMinor + secondBill.paidAmountMinor;
  const totalOutstanding = firstBill.outstandingAmountMinor + secondBill.outstandingAmountMinor;
  assert.equal(totalPaid, 20000);
  assert.equal(totalOutstanding, 20000);
});

test('monthly issuance applies ₹100 credit to an older Additional Bill before a ₹1800 monthly bill', async () => {
  const f = fixture();
  const older = await f.run();
  const scope = {communityId: 'C', residentId: 'r1', currency: 'INR'};
  const account = buildResidentFinancialAccount({...scope, createdAt: fixedNow()});
  const credit = buildCreditEntry({...scope, eventType: 'issued', sourceType: 'payment_excess',
    sourceId: 'older-additional-credit', transactionId: 'older-additional-credit',
    amountMinor: 10000, createdAt: fixedNow()});
  f.set(`residentCreditEntries/${credit.id}`, credit);
  f.set(`residentFinancialAccounts/${account.id}`, {...account, availableCreditMinor: 10000, version: 1});
  await createMonthlyBillingBatchV2Core({db: f.db, auth, now: fixedNow,
    data: {communityId: 'C', scope: 'community', billingPeriod: '2030-02',
      idempotencyKey: 'monthly-after-additional-1', dueDate: '2030-02-15',
      chargeLines: [{lineId: 'maintenance-base', code: 'maintenance', amountMinor: 180000}]}});
  const olderBill = f.db.values.get(`bills/${older.billId}`);
  const monthlyId = monthlyBillIdV2('C', 'f1', '2030-02');
  const monthly = f.db.values.get(`bills/${monthlyId}`);
  assert.equal(olderBill.creditAppliedMinor, 10000);
  assert.equal(olderBill.outstandingAmountMinor, 10000);
  assert.equal(monthly.creditAppliedMinor, 0);
  assert.equal(monthly.outstandingAmountMinor, 180000);
});

test('older recurring bill followed by Additional Bill retains oldest-first credit allocation', async () => {
  const f = fixture();
  await createMonthlyBillingBatchV2Core({db: f.db, auth, now: fixedNow,
    data: {communityId: 'C', scope: 'community', billingPeriod: '2030-01',
      idempotencyKey: 'older-recurring-before-additional', dueDate: '2030-01-25',
      chargeLines: [{lineId: 'maintenance-base', code: 'maintenance', amountMinor: 180000}]}});
  const scope = {communityId: 'C', residentId: 'r1', currency: 'INR'};
  const account = buildResidentFinancialAccount({...scope, createdAt: fixedNow()});
  const credit = buildCreditEntry({...scope, eventType: 'issued', sourceType: 'payment_excess',
    sourceId: 'recurring-credit', transactionId: 'recurring-credit',
    amountMinor: 10000, createdAt: fixedNow()});
  f.set(`residentCreditEntries/${credit.id}`, credit);
  f.set(`residentFinancialAccounts/${account.id}`, {...account, availableCreditMinor: 10000, version: 1});
  await f.run({idempotencyKey: 'additional-after-recurring'});
  const recurring = f.db.values.get(`bills/${monthlyBillIdV2('C', 'f1', '2030-01')}`);
  assert.equal(recurring.creditAppliedMinor, 10000);
  assert.equal(recurring.outstandingAmountMinor, 170000);
});

test('monthly issuance excludes fully paid Additional Bills and handles partially paid Additional Bills', async () => {
  for (const [creditMinor, expectedOlderCredit, expectedOlderOutstanding] of [
    [20000, 20000, 0], [10000, 10000, 10000],
  ]) {
    const f = fixture();
    const older = await f.run();
    const scope = {communityId: 'C', residentId: 'r1', currency: 'INR'};
    const account = buildResidentFinancialAccount({...scope, createdAt: fixedNow()});
    const credit = buildCreditEntry({...scope, eventType: 'issued', sourceType: 'payment_excess',
      sourceId: `additional-state-${creditMinor}`, transactionId: `additional-state-${creditMinor}`,
      amountMinor: creditMinor, createdAt: fixedNow()});
    f.set(`residentCreditEntries/${credit.id}`, credit);
    f.set(`residentFinancialAccounts/${account.id}`, {...account, availableCreditMinor: creditMinor, version: 1});
    await createMonthlyBillingBatchV2Core({db: f.db, auth, now: fixedNow,
      data: {communityId: 'C', scope: 'community', billingPeriod: '2030-02',
        idempotencyKey: `monthly-${creditMinor}`, dueDate: '2030-02-15',
        chargeLines: [{lineId: 'maintenance-base', code: 'maintenance', amountMinor: 180000}]}});
    const olderBill = f.db.values.get(`bills/${older.billId}`);
    assert.equal(olderBill.creditAppliedMinor, expectedOlderCredit);
    assert.equal(olderBill.outstandingAmountMinor, expectedOlderOutstanding);
  }
});

test('equal Additional Bill timestamps use deterministic bill ID ordering without double application', async () => {
  const f = fixture();
  const first = await f.run();
  const second = await f.run({idempotencyKey: 'equal-time-second'});
  const scope = {communityId: 'C', residentId: 'r1', currency: 'INR'};
  f.patch(`bills/${first.billId}`, {createdAt: f.db.values.get(`bills/${second.billId}`).createdAt});
  f.patch(`bills/${second.billId}`, {createdAt: f.db.values.get(`bills/${first.billId}`).createdAt});
  const account = buildResidentFinancialAccount({...scope, createdAt: fixedNow()});
  const credit = buildCreditEntry({...scope, eventType: 'issued', sourceType: 'payment_excess',
    sourceId: 'equal-time-credit', transactionId: 'equal-time-credit',
    amountMinor: 10000, createdAt: fixedNow()});
  f.set(`residentCreditEntries/${credit.id}`, credit);
  f.set(`residentFinancialAccounts/${account.id}`, {...account, availableCreditMinor: 10000, version: 1});
  await createMonthlyBillingBatchV2Core({db: f.db, auth, now: fixedNow,
    data: {communityId: 'C', scope: 'community', billingPeriod: '2030-02',
      idempotencyKey: 'monthly-equal-time', dueDate: '2030-02-15',
      chargeLines: [{lineId: 'maintenance-base', code: 'maintenance', amountMinor: 180000}]}});
  const applied = [...f.db.values.entries()]
    .filter(([path, event]) => path.startsWith('residentCreditEntries/') && event.eventType === 'applied')
    .map(([, event]) => event);
  assert.equal(applied.length, 1);
  assert.equal(applied[0].amountMinor, 10000);
  assert.equal([first.billId, second.billId].includes(applied[0].billId), true);
  assert.equal(applied[0].billId, [first.billId, second.billId].sort()[0]);
});

test('concurrent monthly issuance and offline payment and repeated issuance do not double-apply credit', async () => {
  const f = fixture();
  const older = await f.run();
  const scope = {communityId: 'C', residentId: 'r1', currency: 'INR'};
  const account = buildResidentFinancialAccount({...scope, createdAt: fixedNow()});
  const credit = buildCreditEntry({...scope, eventType: 'issued', sourceType: 'payment_excess',
    sourceId: 'cross-workflow-credit', transactionId: 'cross-workflow-credit',
    amountMinor: 10000, createdAt: fixedNow()});
  f.set(`residentCreditEntries/${credit.id}`, credit);
  f.set(`residentFinancialAccounts/${account.id}`, {...account, availableCreditMinor: 10000, version: 1});
  const monthly = {communityId: 'C', scope: 'community', billingPeriod: '2030-02',
    idempotencyKey: 'monthly-concurrency-1', dueDate: '2030-02-15',
    chargeLines: [{lineId: 'maintenance-base', code: 'maintenance', amountMinor: 180000}]};
  const monthlyResult = createMonthlyBillingBatchV2Core({db: f.db, auth, now: fixedNow, data: monthly});
  const payment = recordOfflinePaymentV2Core({db: f.db, auth, now: fixedNow,
    data: {communityId: 'C', residentId: 'r1', amountMinor: 10000,
      paymentMethod: 'cash', idempotencyKey: 'cross-workflow-offline-1'}});
  await Promise.all([monthlyResult, payment]);
  await createMonthlyBillingBatchV2Core({db: f.db, auth, now: fixedNow, data: monthly});
  const applications = [...f.db.values.entries()]
    .filter(([path, event]) => path.startsWith('residentCreditEntries/') && event.eventType === 'applied')
    .map(([, event]) => event);
  assert.equal(applications.reduce((sum, event) => sum + event.amountMinor, 0), 10000);
  assert.equal(applications.length, 1);
  assert.equal(f.db.values.get(`bills/${older.billId}`).creditAppliedMinor +
    f.db.values.get(`bills/${monthlyBillIdV2('C', 'f1', '2030-02')}`).creditAppliedMinor, 10000);
});

test('genuinely paid older Additional Bill is excluded by later monthly credit issuance', async () => {
  const f = fixture();
  const older = await f.run();
  const settled = await recordOfflinePaymentV2Core({db: f.db, auth, now: fixedNow,
    data: {communityId: 'C', residentId: 'r1', amountMinor: 20000,
      paymentMethod: 'cash', idempotencyKey: 'fully-settle-additional-before-monthly'}});
  assert.equal(settled.success, true);
  assert.equal(f.db.values.get(`bills/${older.billId}`).status, 'paid');
  assert.equal(f.db.values.get(`bills/${older.billId}`).paidAmountMinor, 20000);
  assert.equal(f.db.values.get(`bills/${older.billId}`).outstandingAmountMinor, 0);

  await createMonthlyBillingBatchV2Core({db: f.db, auth, now: fixedNow,
    data: {communityId: 'C', scope: 'community', billingPeriod: '2030-02',
      idempotencyKey: 'monthly-after-full-additional-payment', dueDate: '2030-02-15',
      chargeLines: [{lineId: 'maintenance-base', code: 'maintenance', amountMinor: 180000}]}});
  const monthly = f.db.values.get(`bills/${monthlyBillIdV2('C', 'f1', '2030-02')}`);
  assert.equal(monthly.creditAppliedMinor, 0);
  assert.equal(monthly.outstandingAmountMinor, 180000);
  assert.equal(f.db.values.get(`bills/${older.billId}`).paidAmountMinor, 20000);
  assert.equal(f.db.values.get(`bills/${older.billId}`).creditAppliedMinor, 0);
  assert.equal(f.db.values.get(`bills/${older.billId}`).outstandingAmountMinor, 0);
  const allocations = [...f.db.values.entries()]
    .filter(([path]) => path.startsWith('paymentAllocations/'))
    .map(([, event]) => event);
  assert.equal(allocations.length, 1);
  assert.equal(allocations[0].billId, older.billId);
  assert.equal(allocations[0].amountMinor, 20000);
});

test('genuinely partial Additional Bill payment remains consistent when credit and monthly billing follow', async () => {
  const f = fixture();
  const older = await f.run();
  const settled = await recordOfflinePaymentV2Core({db: f.db, auth, now: fixedNow,
    data: {communityId: 'C', residentId: 'r1', amountMinor: 10000,
      paymentMethod: 'cash', idempotencyKey: 'partial-settle-additional-before-credit'}});
  assert.equal(settled.success, true);
  assert.equal(f.db.values.get(`bills/${older.billId}`).status, 'partially_paid');
  assert.equal(f.db.values.get(`bills/${older.billId}`).paidAmountMinor, 10000);
  assert.equal(f.db.values.get(`bills/${older.billId}`).outstandingAmountMinor, 10000);

  const scope = {communityId: 'C', residentId: 'r1', currency: 'INR'};
  const accountId = require('../src/billing_v2_ledger').residentFinancialAccountId(scope);
  const account = f.db.values.get(`residentFinancialAccounts/${accountId}`);
  const credit = buildCreditEntry({...scope, eventType: 'issued', sourceType: 'payment_excess',
    sourceId: 'credit-after-partial-additional-payment', transactionId: 'credit-after-partial-additional-payment',
    amountMinor: 10000, createdAt: fixedNow()});
  f.set(`residentCreditEntries/${credit.id}`, credit);
  f.patch(`residentFinancialAccounts/${accountId}`, {
    availableCreditMinor: 10000,
    version: account.version + 1,
  });

  await createMonthlyBillingBatchV2Core({db: f.db, auth, now: fixedNow,
    data: {communityId: 'C', scope: 'community', billingPeriod: '2030-02',
      idempotencyKey: 'monthly-after-partial-additional-payment', dueDate: '2030-02-15',
      chargeLines: [{lineId: 'maintenance-base', code: 'maintenance', amountMinor: 180000}]}});
  const olderBill = f.db.values.get(`bills/${older.billId}`);
  const monthly = f.db.values.get(`bills/${monthlyBillIdV2('C', 'f1', '2030-02')}`);
  assert.equal(olderBill.paidAmountMinor, 10000);
  assert.equal(olderBill.creditAppliedMinor, 10000);
  assert.equal(olderBill.outstandingAmountMinor, 0);
  assert.equal(olderBill.status, 'paid');
  assert.equal(monthly.creditAppliedMinor, 0);
  assert.equal(monthly.outstandingAmountMinor, 180000);
  assert.equal(f.db.values.get(`residentFinancialAccounts/${accountId}`).availableCreditMinor, 0);

  const allocations = [...f.db.values.entries()]
    .filter(([path]) => path.startsWith('paymentAllocations/'))
    .map(([, event]) => event);
  assert.equal(allocations.length, 1);
  assert.equal(allocations[0].billId, older.billId);
  assert.equal(allocations[0].amountMinor, 10000);
  const applications = [...f.db.values.entries()]
    .filter(([path]) => path.startsWith('residentCreditEntries/'))
    .map(([, event]) => event)
    .filter(event => event.eventType === 'applied');
  assert.equal(applications.length, 1);
  assert.equal(applications[0].billId, older.billId);
  assert.equal(applications[0].amountMinor, 10000);
});

test('due-date-first ordering wins when earlier-created Additional Bill has a later due date', async () => {
  const f = fixture();
  const earlierCreated = await f.run({
    idempotencyKey: 'creation-first-due-later',
    dueDate: '2030-01-25',
  });
  const laterCreated = await f.run({
    idempotencyKey: 'creation-later-due-earlier',
    dueDate: '2030-01-20',
  });
  const scope = {communityId: 'C', residentId: 'r1', currency: 'INR'};
  const account = buildResidentFinancialAccount({...scope, createdAt: fixedNow()});
  const credit = buildCreditEntry({...scope, eventType: 'issued', sourceType: 'payment_excess',
    sourceId: 'due-date-first-credit', transactionId: 'due-date-first-credit',
    amountMinor: 10000, createdAt: fixedNow()});
  f.set(`residentCreditEntries/${credit.id}`, credit);
  f.set(`residentFinancialAccounts/${account.id}`, {...account, availableCreditMinor: 10000, version: 1});

  await createMonthlyBillingBatchV2Core({db: f.db, auth, now: fixedNow,
    data: {communityId: 'C', scope: 'community', billingPeriod: '2030-02',
      idempotencyKey: 'monthly-due-date-first', dueDate: '2030-02-15',
      chargeLines: [{lineId: 'maintenance-base', code: 'maintenance', amountMinor: 180000}]}});
  const earlierBill = f.db.values.get(`bills/${earlierCreated.billId}`);
  const laterBill = f.db.values.get(`bills/${laterCreated.billId}`);
  assert.ok(earlierBill.createdAt.toMillis() <= laterBill.createdAt.toMillis());
  assert.ok(earlierBill.dueDate.toMillis() > laterBill.dueDate.toMillis());
  assert.equal(laterBill.creditAppliedMinor, 10000);
  assert.equal(laterBill.outstandingAmountMinor, 10000);
  assert.equal(earlierBill.creditAppliedMinor, 0);
  assert.equal(earlierBill.outstandingAmountMinor, 20000);
});

test('document ID issuance preserves historical numbers and counters and skips legacy collisions', async () => {
  const f = fixture();
  f.set(`invoiceCounters/${invoiceCounterId('C', 2030)}`, {
    communityId: 'C', year: 2030, communityCode: 'HOM', lastSequence: 7,
  });
  const old = {communityId: 'C', invoiceNumber: 'HN-HOM-2030-000007'};
  const collision = {communityId: 'OTHER', invoiceNumber: 'HN-C-2030-000008'};
  f.set('bills/historical', old);
  f.set('bills/other-historical', collision);
  f.db.values.delete('communityInvoiceCodes/HOM');
  const result = await f.run();
  assert.equal(result.invoiceNumber, 'HN-C-2030-000009');
  assert.equal(f.db.values.get(`invoiceCounters/${invoiceCounterId('C', 2030)}`).lastSequence, 9);
  assert.deepEqual(f.db.values.get('bills/historical'), old);
  assert.deepEqual(f.db.values.get('bills/other-historical'), collision);
});

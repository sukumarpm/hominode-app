// Resident statement support for V2 additional (ad_hoc) bills alongside recurring bills.
// Documents are produced by the real issuance cores, not hand-written.
const test = require('node:test');
const assert = require('node:assert/strict');
const {Timestamp} = require('firebase-admin/firestore');
const {sosStore} = require('./helpers/sos_store');
const {createMonthlyBillingBatchV2Core: issueMonthly, monthlyBillIdV2} = require('../src/billing_batch');
const {createAdditionalBillCore: issueAdditional} = require('../src/billing_additional');
const {recordOfflinePaymentV2Core: payOffline} = require('../src/payment_v2');
const {getResidentBillingV2StatementCore: statementCore} = require('../src/billing_v2_resident_statement');

const phone = {phone_number: '+639171234567', firebase: {sign_in_provider: 'phone'}};
const adminAuth = {uid: 'a', token: phone};
const residentAuth = uid => ({uid, token: phone});
const now = () => Date.parse('2030-01-15T00:00:00Z');
const line = (lineId, code, amountMinor) => ({lineId, code, amountMinor});

function fixture() {
  const db = sosStore();
  const set = (path, value) => db.values.set(path, value);
  const get = path => db.values.get(path);
  const patch = (path, value) => set(path, {...get(path), ...value});
  set('admins/a', {uid: 'a', role: 'admin', isActive: true, authorizedCommunityIds: ['C']});
  set('communities/C', {isActive: true, name: 'Community', timeZone: 'Asia/Manila', communityCode: 'HOM'});
  set('communityInvoiceCodes/HOM', {schemaVersion: 1, communityId: 'C', communityCode: 'HOM'});
  set('buildings/b', {communityId: 'C'});
  for (const [uid, flat] of [['r', 'f'], ['r2', 'f2']]) {
    set(`flats/${flat}`, {communityId: 'C', buildingId: 'b', status: 'occupied', residentUserId: uid,
      flatLabel: `Unit ${flat}`});
    set(`users/${uid}`, {uid, role: 'resident', communityId: 'C', buildingId: 'b', flatId: flat,
      isActive: true, approvalStatus: 'approved', status: 'active', name: `Resident ${uid}`});
  }
  const statement = (period, uid = 'r', data = {}) => statementCore({db, auth: residentAuth(uid), now,
    data: {billingPeriod: period, ...data}});
  const recurring = async (period, amountMinor, flatId = 'f') => {
    await issueMonthly({db, auth: adminAuth, now, data: {communityId: 'C', scope: 'community',
      billingPeriod: period, idempotencyKey: `monthly-${period}-${amountMinor}`,
      chargeLines: [line('base', 'maintenance', amountMinor)], dueDate: '2030-02-15'}});
    return monthlyBillIdV2('C', flatId, period);
  };
  const additional = async (period, amountMinor, flatId = 'f', key = `additional-${period}-${amountMinor}-${flatId}`) =>
    (await issueAdditional({db, auth: adminAuth, now, data: {communityId: 'C', flatId, billingPeriod: period,
      dueDate: '2030-01-25', idempotencyKey: key, reason: 'Extra service',
      chargeLines: [line('extra', 'maintenance', amountMinor)]}})).billId;
  const pay = (amountMinor, residentId = 'r') => payOffline({db, auth: adminAuth, now, data: {communityId: 'C',
    residentId, amountMinor, paymentMethod: 'cash', idempotencyKey: `pay-${residentId}-${amountMinor}`}});
  return {db, set, get, patch, statement, recurring, additional, pay};
}

test('recurring-only accounts keep the existing statement behaviour', async () => {
  const f = fixture();
  const billId = await f.recurring('2030-01', 100000);
  const result = await f.statement('2030-01');
  assert.deepEqual(result.bills.map(bill => bill.billId), [billId]);
  assert.equal(result.summary.billsCount, 1);
  assert.equal(result.summary.billedMinor, 100000);
  assert.equal(result.summary.outstandingMinor, 100000);
});

test('an additional-only account returns its bill in the right period (previously invalid_bill_document)', async () => {
  const f = fixture();
  const billId = await f.additional('2030-01', 190000);
  const result = await f.statement('2030-01');
  assert.equal(result.bills.length, 1);
  const [bill] = result.bills;
  assert.equal(bill.billId, billId);
  assert.match(billId, /^additional_[0-9a-f]{64}$/);
  assert.equal(bill.billingPeriod, '2030-01');
  assert.equal(bill.amountMinor, 190000);
  assert.equal(bill.outstandingMinor, 190000);
  assert.equal(bill.status, 'pending');
  assert.equal(bill.invoiceNumber, 'HN-HOM-2030-000001');
  assert.deepEqual(bill.chargeLines, [{lineId: 'extra', code: 'maintenance', label: 'Maintenance', amountMinor: 190000}]);
  assert.deepEqual(result.summary.statusCounts, {pending: 1, partially_paid: 0, paid: 0, overdue: 0});
  // Another period of the same account is unaffected and empty.
  assert.equal((await f.statement('2030-03')).bills.length, 0);
});

test('mixed recurring and additional bills are listed per period without double counting', async () => {
  const f = fixture();
  const monthly = await f.recurring('2030-01', 100000);
  const extraJanuary = await f.additional('2030-01', 20000);
  const extraFebruary = await f.additional('2030-02', 5000);

  const january = await f.statement('2030-01');
  assert.deepEqual(january.bills.map(bill => bill.billId).sort(), [monthly, extraJanuary].sort());
  assert.equal(january.summary.billsCount, 2);
  assert.equal(january.summary.billedMinor, 120000);
  assert.equal(january.summary.outstandingMinor, 120000);

  const february = await f.statement('2030-02');
  assert.deepEqual(february.bills.map(bill => bill.billId), [extraFebruary]);
  assert.equal(february.summary.billedMinor, 5000);
});

test('a payment spanning recurring and additional bills is counted once, with excess credit separate', async () => {
  const f = fixture();
  const monthly = await f.recurring('2030-01', 100000);
  const extra = await f.additional('2030-01', 20000);
  await f.pay(125000);

  const result = await f.statement('2030-01');
  assert.equal(result.summary.billedMinor, 120000);
  assert.equal(result.summary.paidAllocationMinor, 120000);
  assert.equal(result.summary.outstandingMinor, 0);
  assert.equal(result.summary.availableCreditMinor, 5000);
  assert.deepEqual(result.summary.statusCounts, {pending: 0, partially_paid: 0, paid: 2, overdue: 0});
  const byId = Object.fromEntries(result.bills.map(bill => [bill.billId, bill]));
  assert.equal(byId[monthly].settlements[0].netAppliedMinor, 100000);
  assert.equal(byId[extra].settlements[0].netAppliedMinor, 20000);
  assert.equal(byId[monthly].settlements[0].transactionId, byId[extra].settlements[0].transactionId);
});

const legacyJanuary = () => ({id: 'legacy-january', communityId: 'C', residentId: 'r', flatId: 'f',
  buildingId: 'b', billingKind: 'recurring', billingPeriod: '2030-01', status: 'pending', amount: 1900,
  dueDate: Timestamp.fromDate(new Date('2030-02-15T00:00:00Z')),
  createdAt: Timestamp.fromDate(new Date('2030-01-01T00:00:00Z')), chargeType: 'maintenance'});

test('an additional bill no longer hides a legacy recurring bill for the same unit and period', async () => {
  const f = fixture();
  f.set('bills/legacy-january', legacyJanuary());
  const extra = await f.additional('2030-01', 20000);
  const result = await f.statement('2030-01', 'r', {includeLegacy: true});
  assert.deepEqual(result.bills.map(bill => bill.billId).sort(), ['legacy-january', extra].sort());
  assert.equal(result.summary.billedMinor, 190000 + 20000);
});

test('a recurring V2 bill still supersedes a legacy bill for the same unit and period', async () => {
  const f = fixture();
  const monthly = await f.recurring('2030-01', 100000);
  const extra = await f.additional('2030-01', 20000);
  f.set('bills/legacy-january', legacyJanuary());
  const result = await f.statement('2030-01', 'r', {includeLegacy: true});
  assert.deepEqual(result.bills.map(bill => bill.billId).sort(), [monthly, extra].sort());
});

test('another resident’s additional bill is never returned, counted or able to break this statement', async () => {
  const f = fixture();
  const mine = await f.additional('2030-01', 20000, 'f');
  const theirs = await f.additional('2030-01', 99900, 'f2');
  const result = await f.statement('2030-01', 'r');
  assert.deepEqual(result.bills.map(bill => bill.billId), [mine]);
  assert.equal(result.summary.billedMinor, 20000);
  assert.deepEqual((await f.statement('2030-01', 'r2')).bills.map(bill => bill.billId), [theirs]);

  // Corrupting the other resident's bill must not affect this resident, only its owner.
  f.patch(`bills/${theirs}`, {currentRevisionId: 'revision_9'});
  assert.equal((await f.statement('2030-01', 'r')).bills.length, 1);
  await assert.rejects(f.statement('2030-01', 'r2'), /invalid_bill_document/);
});

test('invalid additional bills fail closed with a specific reason', async () => {
  const cases = [
    ['id is not additional_<sha256>', async f => {
      const id = await f.additional('2030-01', 20000);
      f.db.values.set('bills/copied-additional', f.get(`bills/${id}`));
      f.db.values.delete(`bills/${id}`);
      f.db.values.set('bills/copied-additional/revisions/revision_1', f.get(`bills/${id}/revisions/revision_1`));
    }, /invalid_bill_document/],
    ['billing kind switched to recurring', async f => {
      const id = await f.additional('2030-01', 20000);
      f.patch(`bills/${id}`, {billingKind: 'recurring'});
    }, /invalid_bill_document/],
    ['bill owner mismatch (userId)', async f => {
      const id = await f.additional('2030-01', 20000);
      f.patch(`bills/${id}`, {userId: 'r2'});
    }, /invalid_bill_document/],
    ['non-INR currency', async f => {
      const id = await f.additional('2030-01', 20000);
      f.patch(`bills/${id}`, {currency: 'USD'});
    }, /invalid_bill_document/],
    ['created timestamp is not a Timestamp', async f => {
      const id = await f.additional('2030-01', 20000);
      f.patch(`bills/${id}`, {createdAt: 'yesterday'});
    }, /invalid_bill_document/],
    ['revision document missing', async f => {
      const id = await f.additional('2030-01', 20000);
      f.db.values.delete(`bills/${id}/revisions/revision_1`);
    }, /bill_revision_mismatch/],
    ['revision amount tampered', async f => {
      const id = await f.additional('2030-01', 20000);
      f.patch(`bills/${id}/revisions/revision_1`, {amountMinor: 20001});
    }, /bill_revision_mismatch/],
    ['paid amount disagrees with the ledger', async f => {
      const id = await f.additional('2030-01', 20000);
      f.patch(`bills/${id}`, {paidAmountMinor: 100, outstandingAmountMinor: 19900});
    }, /ledger_projection_mismatch/],
  ];
  for (const [label, corrupt, expected] of cases) {
    const f = fixture();
    await corrupt(f);
    await assert.rejects(f.statement('2030-01'), expected, label);
  }
});

test('recurring bills keep their strict contract', async () => {
  const f = fixture();
  const id = await f.recurring('2030-01', 100000);
  const original = {...f.get(`bills/${id}`)};
  for (const [label, change, expected] of [
    ['missing billing batch', {billingBatchId: undefined}, /invalid_bill_document/],
    ['wrong monthly identity', {flatId: 'f2'}, /invalid_bill_document/],
    ['revision number zero', {revisionNo: 0}, /invalid_bill_document/],
  ]) {
    f.set(`bills/${id}`, {...original, ...change});
    await assert.rejects(f.statement('2030-01'), expected, label);
  }
  f.set(`bills/${id}`, original);
  assert.equal((await f.statement('2030-01')).bills.length, 1);
});

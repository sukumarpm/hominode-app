const assert = require('node:assert/strict');
const {Timestamp} = require('firebase-admin/firestore');
const {createMonthlyBillingBatchV2Core: issue} = require('../../src/billing_batch');
const {createAdditionalBillCore: issueAdditional} = require('../../src/billing_additional');
const ledger = require('../../src/billing_v2_ledger');
const {fixture, auth, now} = require('./payment_v2_cases');

const lines = amountMinor => [{lineId: 'base', code: 'maintenance', amountMinor}];

function assertMinorUnits(report) {
  const values = [
    report.generatedAtMs,
    report.liabilitySummary.billsCount,
    report.liabilitySummary.billedMinor,
    report.liabilitySummary.paidAllocationMinor,
    report.liabilitySummary.creditAppliedMinor,
    report.liabilitySummary.outstandingMinor,
    report.liabilitySummary.overdueOutstandingMinor,
    report.liabilitySummary.statusCounts.pending,
    report.liabilitySummary.statusCounts.partially_paid,
    report.liabilitySummary.statusCounts.paid,
    report.liabilitySummary.statusCounts.overdue,
    report.collectionActivity.transactionCount,
    report.collectionActivity.totalReceivedMinor,
    report.collectionActivity.methods.upi.count,
    report.collectionActivity.methods.upi.totalMinor,
    report.collectionActivity.methods.cash.count,
    report.collectionActivity.methods.cash.totalMinor,
    report.collectionActivity.methods.bank_transfer.count,
    report.collectionActivity.methods.bank_transfer.totalMinor,
    report.collectionActivity.methods.cheque.count,
    report.collectionActivity.methods.cheque.totalMinor,
    report.creditPosition.accountsCount,
    report.creditPosition.residentsWithCreditCount,
    report.creditPosition.totalAvailableCreditMinor,
  ];
  for (const value of values) {
    assert.equal(Number.isSafeInteger(value), true);
    assert.equal(value >= 0, true);
  }
}

async function createSecondResidentMarchBills(f) {
  await f.ref('flats/f2').set({communityId: 'C', buildingId: 'b', status: 'occupied', residentUserId: 'r2'});
  await f.ref('users/r2').set({
    uid: 'r2',
    role: 'resident',
    isActive: true,
    approvalStatus: 'approved',
    status: 'active',
    communityId: 'C',
    buildingId: 'b',
    flatId: 'f2',
  });
  await issue({
    db: f.db,
    auth,
    now: () => Date.parse('2030-03-15T00:00:00Z'),
    data: {
      communityId: 'C',
      scope: 'units',
      flatIds: ['f', 'f2'],
      billingPeriod: '2030-03',
      idempotencyKey: 'issue-2030-03-units',
      chargeLines: lines(500),
      dueDate: '2030-04-15',
    },
  });
}

function billingV2ReportCases(test, environment, reportCore) {
  const report = (db, billingPeriod, options = {}) => reportCore({
    db,
    auth,
    data: {communityId: 'C', billingPeriod},
    now: options.now || now,
  });

  test('financial report returns zero totals when no V2 billing activity exists', async () => {
    const f = await fixture(environment, []);
    const result = await report(f.db, '2030-01');
    assert.equal(result.success, true);
    assert.equal(result.communityId, 'C');
    assert.equal(result.billingPeriod, '2030-01');
    assert.deepEqual(result.liabilitySummary, {
      billsCount: 0,
      billedMinor: 0,
      paidAllocationMinor: 0,
      creditAppliedMinor: 0,
      outstandingMinor: 0,
      overdueOutstandingMinor: 0,
      statusCounts: {pending: 0, partially_paid: 0, paid: 0, overdue: 0},
    });
    assert.deepEqual(result.collectionActivity, {
      transactionCount: 0,
      totalReceivedMinor: 0,
      methods: {
        upi: {count: 0, totalMinor: 0},
        cash: {count: 0, totalMinor: 0},
        bank_transfer: {count: 0, totalMinor: 0},
        cheque: {count: 0, totalMinor: 0},
      },
    });
    assert.deepEqual(result.creditPosition, {
      accountsCount: 0,
      residentsWithCreditCount: 0,
      totalAvailableCreditMinor: 0,
    });
    assertMinorUnits(result);
  });

  test('liability summary tracks unpaid, partial and paid progression for the same period', async () => {
    const f = await fixture(environment, [1000]);

    const unpaid = await report(f.db, '2030-01');
    assert.equal(unpaid.liabilitySummary.billedMinor, 1000);
    assert.equal(unpaid.liabilitySummary.paidAllocationMinor, 0);
    assert.equal(unpaid.liabilitySummary.outstandingMinor, 1000);
    assert.equal(unpaid.liabilitySummary.statusCounts.pending, 1);

    await f.pay({amountMinor: 400, idempotencyKey: 'partial-cash'});
    const partial = await report(f.db, '2030-01');
    assert.equal(partial.liabilitySummary.paidAllocationMinor, 400);
    assert.equal(partial.liabilitySummary.outstandingMinor, 600);
    assert.equal(partial.liabilitySummary.statusCounts.partially_paid, 1);
    assert.equal(partial.collectionActivity.totalReceivedMinor, 400);
    assert.equal(partial.collectionActivity.methods.cash.totalMinor, 400);

    await f.pay({amountMinor: 600, idempotencyKey: 'remaining-cash'});
    const paid = await report(f.db, '2030-01');
    assert.equal(paid.liabilitySummary.paidAllocationMinor, 1000);
    assert.equal(paid.liabilitySummary.outstandingMinor, 0);
    assert.equal(paid.liabilitySummary.statusCounts.paid, 1);
    assert.equal(paid.collectionActivity.totalReceivedMinor, 1000);
    assert.equal(paid.collectionActivity.transactionCount, 2);
    assertMinorUnits(paid);
  });

  test('financial report reconciles credit automatically applied during later bill issuance', async () => {
    const f = await fixture(environment, [1000]);
    await f.pay({amountMinor: 1100, idempotencyKey: 'issue-resident-credit'});
    await issue({db: f.db, auth, now: () => Date.parse('2030-02-15T00:00:00Z'),
      data: {communityId: 'C', scope: 'community', billingPeriod: '2030-02', idempotencyKey: 'issue-february-credit',
        chargeLines: lines(1000), dueDate: '2030-03-15'}});
    const result = await report(f.db, '2030-02');
    assert.equal(result.liabilitySummary.billedMinor, 1000);
    assert.equal(result.liabilitySummary.creditAppliedMinor, 100);
    assert.equal(result.liabilitySummary.outstandingMinor, 900);
    assert.equal(result.liabilitySummary.statusCounts.partially_paid, 1);
    assert.equal(result.creditPosition.totalAvailableCreditMinor, 0);
    assertMinorUnits(result);
  });

  test('overdue outstanding is computed from local due-date context', async () => {
    const f = await fixture(environment, [1000]);
    const overdue = await report(f.db, '2030-01', {now: () => Date.parse('2030-02-15T16:00:00Z')});
    assert.equal(overdue.liabilitySummary.statusCounts.overdue, 1);
    assert.equal(overdue.liabilitySummary.overdueOutstandingMinor, 1000);
    assert.equal(overdue.liabilitySummary.outstandingMinor, 1000);
    assertMinorUnits(overdue);
  });

  test('collection activity uses local month and provides exact method breakdown including direct UPI', async () => {
    const f = await fixture(environment, [100, 100, 100, 100]);
    const proof = await f.proof(100, 0, 'upi-proof-jan');
    await proof.approve();
    await f.pay({amountMinor: 100, paymentMethod: 'cash', idempotencyKey: 'cash-jan'});
    await f.pay({amountMinor: 100, paymentMethod: 'bank_transfer', idempotencyKey: 'bank-jan'});
    await f.pay({amountMinor: 100, paymentMethod: 'cheque', idempotencyKey: 'cheque-jan'});

    const result = await report(f.db, '2030-01');
    assert.equal(result.collectionActivity.transactionCount, 4);
    assert.equal(result.collectionActivity.totalReceivedMinor, 400);
    assert.deepEqual(result.collectionActivity.methods, {
      upi: {count: 1, totalMinor: 100},
      cash: {count: 1, totalMinor: 100},
      bank_transfer: {count: 1, totalMinor: 100},
      cheque: {count: 1, totalMinor: 100},
    });
    assertMinorUnits(result);
  });

  test('single transaction spanning multiple bills is reflected per-period in liability totals', async () => {
    const f = await fixture(environment, [1000, 1200]);
    await f.pay({amountMinor: 1500, idempotencyKey: 'span-two-bills'});

    const jan = await report(f.db, '2030-01');
    assert.equal(jan.liabilitySummary.paidAllocationMinor, 1000);
    assert.equal(jan.liabilitySummary.outstandingMinor, 0);
    assert.equal(jan.liabilitySummary.statusCounts.paid, 1);
    assert.equal(jan.collectionActivity.totalReceivedMinor, 1500);

    const feb = await report(f.db, '2030-02');
    assert.equal(feb.liabilitySummary.billedMinor, 1200);
    assert.equal(feb.liabilitySummary.paidAllocationMinor, 500);
    assert.equal(feb.liabilitySummary.outstandingMinor, 700);
    assert.equal(feb.liabilitySummary.statusCounts.partially_paid, 1);
    assertMinorUnits(feb);
  });

  test('excess received amount appears as resident credit and downward revision preserves attribution via credit issuance', async () => {
    const f = await fixture(environment, [1000]);
    await f.pay({amountMinor: 1300, idempotencyKey: 'excess-credit'});

    const withExcess = await report(f.db, '2030-01');
    assert.equal(withExcess.liabilitySummary.paidAllocationMinor, 1000);
    assert.equal(withExcess.liabilitySummary.outstandingMinor, 0);
    assert.equal(withExcess.creditPosition.totalAvailableCreditMinor, 300);
    assert.equal(withExcess.creditPosition.residentsWithCreditCount, 1);

    await f.revision(800);
    const revised = await report(f.db, '2030-01');
    assert.equal(revised.liabilitySummary.billedMinor, 800);
    assert.equal(revised.liabilitySummary.paidAllocationMinor, 800);
    assert.equal(revised.liabilitySummary.outstandingMinor, 0);
    assert.equal(revised.creditPosition.totalAvailableCreditMinor, 500);
    assert.equal(revised.collectionActivity.totalReceivedMinor, 1300);
    assertMinorUnits(revised);
  });

  test('multiple residents in one community aggregate correctly', async () => {
    const f = await fixture(environment, []);
    await createSecondResidentMarchBills(f);
    await f.pay({amountMinor: 500, idempotencyKey: 'march-resident-r'});

    const result = await report(f.db, '2030-03');
    assert.equal(result.liabilitySummary.billsCount, 2);
    assert.equal(result.liabilitySummary.billedMinor, 1000);
    assert.equal(result.liabilitySummary.paidAllocationMinor, 500);
    assert.equal(result.liabilitySummary.outstandingMinor, 500);
    assert.equal(result.liabilitySummary.statusCounts.paid, 1);
    assert.equal(result.liabilitySummary.statusCounts.pending, 1);
    assert.equal(result.creditPosition.accountsCount, 1);
    assertMinorUnits(result);
  });

  test('cross-community data is ignored by community-scoped report queries', async () => {
    const f = await fixture(environment, [1000]);
    await f.ref('bills/foreign-bill').set({
      schemaVersion: 2,
      communityId: 'D',
      residentId: 'foreign',
      flatId: 'f2',
      buildingId: 'b2',
      currency: 'INR',
      billingKind: 'recurring',
      billingPeriod: '2030-01',
      amountMinor: 9999,
      paidAmountMinor: 0,
      creditAppliedMinor: 0,
      outstandingAmountMinor: 9999,
      status: 'pending',
      dueDateKey: '2030-02-15',
      timeZone: 'Asia/Manila',
      dueDate: Timestamp.fromMillis(Date.parse('2030-02-14T16:00:00Z')),
    });
    await f.ref('paymentTransactions/foreign-tx').set({
      schemaVersion: 2,
      id: 'foreign-tx',
      communityId: 'D',
      residentId: 'foreign',
      currency: 'INR',
      amountMinor: 9999,
      method: 'cash',
      sourceType: 'admin_cash',
      sourceId: 'foreign',
      sourceState: 'received',
      reference: null,
      receivedAt: now(),
      createdAt: now(),
    });

    const result = await report(f.db, '2030-01');
    assert.equal(result.liabilitySummary.billsCount, 1);
    assert.equal(result.liabilitySummary.billedMinor, 1000);
    assert.equal(result.collectionActivity.totalReceivedMinor, 0);
    assert.equal(result.collectionActivity.transactionCount, 0);
    assertMinorUnits(result);
  });

  test('forged bill projections fail closed with failed-precondition', async () => {
    const f = await fixture(environment, [1000]);
    await f.patch(`bills/${f.bills[0]}`, {paidAmountMinor: 1});
    await assert.rejects(report(f.db, '2030-01'), {
      code: 'failed-precondition',
      message: /billing_v2_financial_report_ledger_projection_mismatch/,
    });
  });
}

function detailedReportCases(test, environment, reportCore) {
  const range = {communityId: 'C', fromMs: Date.parse('2030-01-01T00:00:00Z'), toMs: Date.parse('2030-01-31T23:59:59.999Z')};
  const report = (db, data = {}, actor = auth) => reportCore({db, auth: actor, now, data: {...range, ...data}});

  test('same-name residents keep V1 verified UPI history and V2 ledger separate', async () => {
    const f = await fixture(environment);
    await f.patch('users/r', {name: 'test acct 6', phoneNumber: '+919500000000', flatLabel: 'P016'});
    await f.pay({amountMinor: 500});
    const old = Timestamp.fromMillis(Date.parse('2022-03-10T10:20:30Z'));
    await f.ref('accountDeletionRequests/deleted').set({uid: 'former', sourceApp: 'resident', status: 'completed',
      communityId: 'C', communityScopeVerified: true, retainedResidentIdentity: {name: 'test acct 6', phoneNumber: '+16505553436', unit: 'V015', residentType: 'owner'}});
    await f.ref('bills/legacy').set({communityId: 'C', residentId: 'former', flatId: 'v015', flatLabel: 'V015',
      residentName: 'test acct 6', amount: 100, status: 'paid', paymentId: 'upi1', paidAt: old, createdAt: old, billingPeriod: '2022-03'});
    await f.ref('payments/upi1').set({id: 'upi1', communityId: 'C', userId: 'former', billId: 'legacy',
      amount: 100, status: 'completed', method: 'upi', transactionId: 'UPI-REFERENCE', paymentDate: old, createdAt: old});
    await f.ref('payments/pending').set({id: 'pending', communityId: 'C', userId: 'former', billId: 'legacy', amount: 100, status: 'pending'});
    await f.ref('payments/other').set({id: 'other', communityId: 'D', userId: 'former', amount: 999, status: 'completed'});
    const all = await report(f.db, {fromMs: 0, toMs: 253402300799999});
    assert.deepEqual(all.totals, {residentsCount: 2, billedMinor: 11000, paidMinor: 10500, creditAppliedMinor: 0, availableCreditMinor: 0, outstandingMinor: 500});
    const former = all.rows.find(row => row.residentId === 'former');
    assert.deepEqual([former.identity.name, former.identity.phone, former.identity.unit, former.identity.deleted], ['test acct 6', '+16505553436', 'V015', true]);
    assert.equal(former.payments.length, 1);
    assert.equal(former.payments[0].reference, 'UPI-REFERENCE');
    assert.equal(former.payments[0].receivedAtMs, old.toMillis());
    assert.equal(former.bills[0].settlements[0].transactionId, 'upi1');
    const single = await report(f.db, {residentId: 'former', fromMs: 0, toMs: 253402300799999});
    assert.deepEqual(single.rows, [former]);
    assert.equal(single.totals.paidMinor, 10000);
    const options = await report(f.db, {listResidents: true, fromMs: 0, toMs: 253402300799999});
    assert.equal(options.residents.length, 2);
    assert.equal(new Set(options.residents.map(row => row.residentId)).size, 2);
    assert.equal((await report(f.db, {residentId: 'former'})).totals.paidMinor, 0);
  });

  test('ambiguous legacy records produce a history coverage warning', async () => {
    const f = await fixture(environment);
    await f.ref('bills/ambiguous').set({communityId: 'C', amount: 100, status: 'paid'});
    const result = await report(f.db);
    assert(result.coverageWarnings.some(item => item.includes('no reliable resident identity')));
  });

  test('detailed report enforces active community-admin authority and resident scope', async () => {
    const f = await fixture(environment);
    assert.equal((await report(f.db)).totals.billedMinor, 1000);
    await assert.rejects(report(f.db, {}, {uid: 'r', token: auth.token}), {code: 'permission-denied'});
    await assert.rejects(report(f.db, {communityId: 'D'}), {code: 'permission-denied'});
    await f.ref('users/foreign').set({uid: 'foreign', role: 'resident', communityId: 'D'});
    await assert.rejects(report(f.db, {residentId: 'foreign'}), {code: 'not-found'});
    await f.patch('admins/a', {isActive: false});
    await assert.rejects(report(f.db), {code: 'permission-denied'});
  });

  test('detailed report reconciles reversals and credit without counting receipts twice', async () => {
    const f = await fixture(environment);
    await f.pay({amountMinor: 1300});
    await f.revision(800);
    const result = await report(f.db);
    assert.deepEqual(result.totals, {residentsCount: 1, billedMinor: 800, paidMinor: 800,
      creditAppliedMinor: 0, outstandingMinor: 0, availableCreditMinor: 500});
    assert.equal(result.rows[0].bills[0].settlements[0].amountMinor, 800);
    assert.equal(result.rows[0].payments.length, 1);
    assert.equal(result.rows[0].payments[0].receivedAmountMinor, 1300);
    const individual = await report(f.db, {residentId: 'r'});
    assert.deepEqual(individual.totals, result.totals);
    assert.deepEqual(individual.rows, result.rows);
  });

  test('detailed report includes credit-only partial settlement and net totals across residents', async () => {
    const f = await fixture(environment);
    await f.pay({amountMinor: 1100});
    await createSecondResidentMarchBills(f);
    const result = await report(f.db, {fromMs: Date.parse('2030-03-01T00:00:00Z'), toMs: Date.parse('2030-03-31T23:59:59.999Z')});
    assert.deepEqual(result.totals, {residentsCount: 2, billedMinor: 1000, paidMinor: 0,
      creditAppliedMinor: 100, outstandingMinor: 900, availableCreditMinor: 0});
    const resident = result.rows.find(row => row.residentId === 'r');
    assert.equal(resident.paymentStatus, 'partially_paid');
    assert.equal(resident.bills[0].creditAppliedMinor, 100);
    assert.equal(resident.payments.length, 0);
  });

  test('detailed date boundaries preserve receipt activity even without selected bills', async () => {
    const f = await fixture(environment);
    await f.pay({amountMinor: 1300});
    await f.patch(`bills/${f.bills[0]}`, {createdAt: Timestamp.fromMillis(now() - 1)});
    const result = await report(f.db, {fromMs: now(), toMs: now()});
    assert.equal(result.rows[0].bills.length, 0);
    assert.equal(result.rows[0].payments[0].receivedAtMs, now());
    assert.equal(result.rows[0].payments[0].createdAtMs, now());
    assert.equal(result.rows[0].payments[0].receivedAmountMinor, 1300);
    assert.equal(result.totals.paidMinor, 0);
    assert.equal((await report(f.db, {fromMs: now() + 1})).rows[0].payments.length, 0);
  });

  test('detailed report fails closed on divergent financial projections', async () => {
    const f = await fixture(environment);
    await f.pay({amountMinor: 1300});
    const [[id]] = await f.rows('residentFinancialAccounts');
    await f.patch(`residentFinancialAccounts/${id}`, {availableCreditMinor: 301});
    await assert.rejects(report(f.db), /account_projection_mismatch/);
    await f.patch(`residentFinancialAccounts/${id}`, {availableCreditMinor: 300});
    await f.patch(`bills/${f.bills[0]}`, {paidAmountMinor: 900});
    await assert.rejects(report(f.db), /ledger_projection_mismatch/);
  });
}

// Exercise both report projections against bills created by the authoritative
// issuers. The same cases run against the unit store and Firestore emulator.
function additionalBillReportCases(test, environment, aggregateCore, detailedCore) {
  const range = {fromMs: Date.parse('2030-01-01T00:00:00Z'), toMs: Date.parse('2030-01-31T23:59:59.999Z')};
  const additional = (f, amountMinor = 2000, options = {}) => {
    const {issuedAt = now, ...data} = options;
    return issueAdditional({db: f.db, auth, now: issuedAt, data: {
      communityId: 'C', flatId: 'f', billingPeriod: '2030-01', dueDate: '2030-03-15',
      reason: 'Additional community service', chargeLines: lines(amountMinor),
      idempotencyKey: `report-additional-${amountMinor}`, ...data,
    }});
  };
  const aggregate = (f, billingPeriod = '2030-01', actor = auth, communityId = 'C') =>
    aggregateCore({db: f.db, auth: actor, now, data: {communityId, billingPeriod}});
  const detailed = (f, data = {}, actor = auth) => detailedCore({db: f.db, auth: actor, now,
    data: {communityId: 'C', ...range, ...data}});
  const reports = async (f, period = '2030-01', selectedRange = {}) => {
    const before = [await f.rows('bills'), await f.financialState()];
    const result = [await aggregate(f, period), await detailed(f, selectedRange)];
    // Reporting must never rewrite invoices, projections, allocations or money.
    assert.deepEqual([await f.rows('bills'), await f.financialState()], before);
    return result;
  };
  const sum = (items, field) => Number(items.reduce((total, item) => total + BigInt(item[field]), 0n));
  const reconcile = async (f, [summary, detail], billIds) => {
    const canonical = await Promise.all(billIds.map(billId => f.get(`bills/${billId}`)));
    const reportBills = detail.rows.flatMap(row => row.bills);
    assert.deepEqual(reportBills.map(bill => bill.billId).sort(), [...billIds].sort());
    assert.equal(new Set(reportBills.map(bill => bill.billId)).size, billIds.length);
    assert.equal(summary.liabilitySummary.billsCount, billIds.length);
    for (const [stored, aggregateField, detailedField] of [
      ['amountMinor', 'billedMinor', 'billedMinor'],
      ['paidAmountMinor', 'paidAllocationMinor', 'paidMinor'],
      ['creditAppliedMinor', 'creditAppliedMinor', 'creditAppliedMinor'],
      ['outstandingAmountMinor', 'outstandingMinor', 'outstandingMinor'],
    ]) {
      const expected = sum(canonical, stored);
      assert.equal(summary.liabilitySummary[aggregateField], expected);
      assert.equal(detail.totals[detailedField], expected);
      assert.equal(sum(detail.rows, detailedField), expected);
      assert.equal(sum(reportBills, stored === 'paidAmountMinor' ? 'paidMinor' :
        stored === 'outstandingAmountMinor' ? 'outstandingMinor' : stored), expected);
    }
    assert.equal(detail.totals.billedMinor, detail.totals.paidMinor +
      detail.totals.creditAppliedMinor + detail.totals.outstandingMinor);
    // Independently reconcile each returned bill with the immutable ledger.
    for (const row of detail.rows) {
      const scope = {communityId: 'C', residentId: row.residentId, currency: 'INR'};
      const values = async name => (await f.rows(name)).map(([, value]) => value)
        .filter(value => value.communityId === scope.communityId && value.residentId === scope.residentId);
      const payments = ledger.summarizeAllocations({...scope,
        transactions: await values('paymentTransactions'), events: await values('paymentAllocations')});
      const credits = ledger.summarizeCreditEntries({...scope, entries: await values('residentCreditEntries')});
      for (const bill of row.bills) {
        assert.equal(bill.paidMinor, payments.paidByBill[bill.billId] || 0);
        assert.equal(bill.creditAppliedMinor, credits.creditAppliedByBill[bill.billId] || 0);
        assert.equal(sum(bill.settlements, 'amountMinor'), bill.paidMinor);
      }
      assert.equal(row.availableCreditMinor, credits.availableCreditMinor);
    }
    assert.equal(detail.totals.availableCreditMinor, summary.creditPosition.totalAvailableCreditMinor);
    assertMinorUnits(summary);
  };

  test('aggregate report includes all 3000 paise of mixed server-issued liabilities', async () => {
    const f = await fixture(environment);
    await additional(f);
    const result = await aggregate(f);
    assert.equal(result.liabilitySummary.billedMinor, 3000);
    assert.equal(result.liabilitySummary.billsCount, 2);
    assert.equal(result.collectionActivity.totalReceivedMinor, 0);
  });

  test('detailed report includes all 3000 paise of mixed server-issued liabilities', async () => {
    const f = await fixture(environment);
    const extra = await additional(f);
    const result = await detailed(f);
    assert.equal(result.totals.billedMinor, 3000);
    assert.deepEqual(result.rows[0].bills.map(bill => bill.billId).sort(), [...f.bills, extra.billId].sort());
  });

  test('both reports retain recurring-only reconciliation', async () => {
    const f = await fixture(environment);
    await reconcile(f, await reports(f), f.bills);
  });

  test('additional-only reports preserve stable IDs and count issuance retries once', async () => {
    const f = await fixture(environment, []);
    const extra = await additional(f);
    const retry = await additional(f);
    assert.equal(retry.billId, extra.billId);
    assert.equal(retry.invoiceNumber, extra.invoiceNumber);
    assert.equal(retry.existing, true);
    assert.equal((await f.get(`bills/${extra.billId}`)).invoiceNumber, extra.invoiceNumber);
    await reconcile(f, await reports(f), [extra.billId]);
  });

  test('partially paid additional bills reconcile allocations and overdue outstanding', async () => {
    const f = await fixture(environment, []);
    const extra = await additional(f, 2000, {dueDate: '2030-01-15'});
    await f.pay({amountMinor: 700});
    const results = await reports(f);
    await reconcile(f, results, [extra.billId]);
    assert.equal(results[0].liabilitySummary.paidAllocationMinor, 700);
    assert.equal(results[0].liabilitySummary.outstandingMinor, 1300);
    assert.equal(results[1].rows[0].paymentStatus, 'partially_paid');
    assert.equal(results[1].rows[0].bills[0].status, 'partially_paid');
    const overdue = await aggregateCore({db: f.db, auth, now: () => now() + 86400000,
      data: {communityId: 'C', billingPeriod: '2030-01'}});
    assert.equal(overdue.liabilitySummary.overdueOutstandingMinor, 1300);
    assert.equal(overdue.liabilitySummary.statusCounts.overdue, 1);
    const overdueDetail = await detailedCore({db: f.db, auth, now: () => now() + 86400000,
      data: {communityId: 'C', ...range}});
    assert.equal(overdueDetail.rows[0].bills[0].status, 'overdue');
    assert.equal(overdueDetail.totals.outstandingMinor, 1300);
  });

  test('mixed allocations count one collection once and keep excess credit separate', async () => {
    const f = await fixture(environment);
    const extra = await additional(f);
    await f.pay({amountMinor: 3500});
    const results = await reports(f);
    await reconcile(f, results, [...f.bills, extra.billId]);
    assert.equal(results[0].liabilitySummary.paidAllocationMinor, 3000);
    assert.equal(results[0].collectionActivity.totalReceivedMinor, 3500);
    assert.equal(results[0].collectionActivity.transactionCount, 1);
    assert.equal(results[0].creditPosition.totalAvailableCreditMinor, 500);
    const row = results[1].rows[0];
    assert.equal(row.payments.length, 1);
    assert.equal(row.payments[0].amountMinor, 3000);
    assert.equal(row.payments[0].receivedAmountMinor, 3500);
    assert.equal(new Set(row.bills.flatMap(bill => bill.settlements.map(item => item.transactionId))).size, 1);
    assert.equal(results[0].collectionActivity.totalReceivedMinor,
      results[0].liabilitySummary.paidAllocationMinor + results[0].creditPosition.totalAvailableCreditMinor);
  });

  test('credit applied to a later additional bill is not another collection or payment allocation', async () => {
    const f = await fixture(environment);
    await f.pay({amountMinor: 1500});
    const february = {fromMs: Date.parse('2030-02-01T00:00:00Z'), toMs: Date.parse('2030-02-28T23:59:59.999Z')};
    const extra = await additional(f, 2000, {billingPeriod: '2030-02', issuedAt: () => february.fromMs});
    const results = await reports(f, '2030-02', february);
    await reconcile(f, results, [extra.billId]);
    assert.equal(results[0].liabilitySummary.paidAllocationMinor, 0);
    assert.equal(results[0].liabilitySummary.creditAppliedMinor, 500);
    assert.equal(results[0].liabilitySummary.outstandingMinor, 1500);
    assert.equal(results[0].collectionActivity.totalReceivedMinor, 0);
    assert.equal(results[1].rows[0].payments.length, 0);
    assert.equal(results[1].rows[0].bills[0].settlements.length, 0);
    assert.equal(results[0].creditPosition.totalAvailableCreditMinor, 0);
    const january = await aggregate(f);
    assert.equal(january.collectionActivity.totalReceivedMinor,
      january.liabilitySummary.paidAllocationMinor + results[0].liabilitySummary.creditAppliedMinor);
  });

  test('additional bills respect billing periods and inclusive issue-date ranges independently', async () => {
    const f = await fixture(environment);
    const extraJanuary = await additional(f);
    const februaryStart = Date.parse('2030-02-01T00:00:00Z');
    const extraFebruary = await additional(f, 600, {billingPeriod: '2030-02', issuedAt: () => februaryStart});
    await reconcile(f, await reports(f), [...f.bills, extraJanuary.billId]);
    const february = await reports(f, '2030-02', {fromMs: februaryStart, toMs: februaryStart});
    await reconcile(f, february, [extraFebruary.billId]);
    assert.equal((await detailed(f, {fromMs: februaryStart - 1, toMs: februaryStart - 1})).totals.billedMinor, 0);
    const marchBill = await additional(f, 800, {billingPeriod: '2030-03', idempotencyKey: 'march-issued-in-january'});
    // Period reports select the bill's assigned month; detail selects issuance time.
    assert.equal((await aggregate(f, '2030-03')).liabilitySummary.billedMinor, 800);
    assert.equal((await aggregate(f)).liabilitySummary.billedMinor, 3000);
    const januaryDetail = await detailed(f);
    assert.equal(januaryDetail.totals.billedMinor, 3800);
    assert(januaryDetail.rows[0].bills.some(bill => bill.billId === marchBill.billId));
  });

  test('additional liabilities and collections remain isolated to the authorized community', async () => {
    const f = await fixture(environment);
    const mine = await additional(f);
    await f.patch('admins/a', {authorizedCommunityIds: ['C', 'D']});
    await f.ref('communities/D').set({isActive: true, timeZone: 'Asia/Manila', communityCode: 'TEST-D'});
    await f.ref('communityInvoiceCodes/TEST-D').set({schemaVersion: 1, communityId: 'D', communityCode: 'TEST-D'});
    await f.ref('buildings/bd').set({communityId: 'D'});
    await f.ref('flats/fd').set({communityId: 'D', buildingId: 'bd', status: 'occupied', residentUserId: 'rd'});
    await f.ref('users/rd').set({uid: 'rd', role: 'resident', isActive: true, approvalStatus: 'approved',
      status: 'active', communityId: 'D', buildingId: 'bd', flatId: 'fd'});
    await additional(f, 9000, {communityId: 'D', flatId: 'fd'});
    await f.pay({communityId: 'D', residentId: 'rd', amountMinor: 9500, idempotencyKey: 'foreign-payment'});
    await f.patch('admins/a', {authorizedCommunityIds: ['C']});
    const results = await reports(f);
    await reconcile(f, results, [...f.bills, mine.billId]);
    assert.equal(results[0].collectionActivity.totalReceivedMinor, 0);
    assert.equal(results[1].rows.length, 1);
    await assert.rejects(aggregate(f, '2030-01', auth, 'D'), {code: 'permission-denied'});
    await assert.rejects(detailed(f, {communityId: 'D'}), {code: 'permission-denied'});
    await assert.rejects(detailed(f, {residentId: 'rd'}), {code: 'not-found'});
  });

  test('both additional-bill reports reject Resident and inactive Admin callers', async () => {
    const f = await fixture(environment, []);
    await additional(f);
    await assert.rejects(aggregate(f, '2030-01', {uid: 'r', token: auth.token}), {code: 'permission-denied'});
    await assert.rejects(detailed(f, {}, {uid: 'r', token: auth.token}), {code: 'permission-denied'});
    await f.patch('admins/a', {isActive: false});
    await assert.rejects(aggregate(f), {code: 'permission-denied'});
    await assert.rejects(detailed(f), {code: 'permission-denied'});
  });

  test('additional bills preserve legacy detailed liabilities without counting V1 receipts as V2 collections', async () => {
    const f = await fixture(environment);
    const extra = await additional(f);
    await f.ref('bills/legacy-report').set({communityId: 'C', residentId: 'r', amount: 4.56,
      status: 'paid', paymentId: 'legacy-receipt', paidAt: Timestamp.fromMillis(now()), createdAt: Timestamp.fromMillis(now())});
    await f.ref('payments/legacy-receipt').set({communityId: 'C', userId: 'r', billId: 'legacy-report',
      amount: 4.56, status: 'completed', method: 'upi', transactionId: 'LEGACY-REFERENCE', createdAt: Timestamp.fromMillis(now())});
    const [summary, detail] = await reports(f);
    assert.equal(summary.liabilitySummary.billedMinor, 3000);
    assert.equal(summary.collectionActivity.totalReceivedMinor, 0);
    assert.deepEqual(detail.rows[0].bills.map(bill => bill.billId).sort(), [...f.bills, extra.billId, 'legacy-report'].sort());
    assert.equal(detail.totals.billedMinor, 3456);
    assert.equal(detail.totals.paidMinor, 456);
    assert.equal(detail.totals.outstandingMinor, 3000);
    assert.equal(sum(detail.rows[0].bills, 'amountMinor'), detail.totals.billedMinor);
    assert.equal(detail.rows[0].payments.length, 1);
    assert.equal(detail.rows[0].payments[0].reference, 'LEGACY-REFERENCE');
  });

  test('deleted bill roots and retained revision documents are not counted as liabilities', async () => {
    const f = await fixture(environment);
    const extra = await additional(f);
    await f.ref(`bills/${extra.billId}`).delete();
    assert((await f.ref(`bills/${extra.billId}/revisions/revision_1`).get()).exists);
    await reconcile(f, await reports(f), f.bills);
  });

  for (const status of ['cancelled', 'deleted']) {
    test(`unsupported additional bill status ${status} fails closed instead of entering totals`, async () => {
      const f = await fixture(environment, []);
      const extra = await additional(f);
      await f.patch(`bills/${extra.billId}`, {status});
      await assert.rejects(aggregate(f), /invalid_bill_document/);
      await assert.rejects(detailed(f), /invalid_bill_document/);
    });
  }

  for (const [label, corrupt, expected] of [
    ['missing immutable revision', (f, id) => f.ref(`bills/${id}/revisions/revision_1`).delete(), /bill_revision_mismatch/],
    ['tampered revision amount', (f, id) => f.patch(`bills/${id}/revisions/revision_1`, {amountMinor: 2001}), /bill_revision_mismatch/],
    ['tampered charge lines', (f, id) => f.patch(`bills/${id}`, {chargeLines: lines(2001)}), /bill_revision_mismatch/],
    ['unsupported revision identity', (f, id) => f.patch(`bills/${id}`, {currentRevisionId: 'revision_2'}), /invalid_bill_document/],
    ['forged owner alias', (f, id) => f.patch(`bills/${id}`, {userId: 'another-resident'}), /invalid_bill_document/],
    ['non-integer money', (f, id) => f.patch(`bills/${id}`, {amountMinor: 2000.5}), /invalid_bill_amounts/],
    ['divergent paid projection', (f, id) => f.patch(`bills/${id}`, {paidAmountMinor: 1, outstandingAmountMinor: 1999}), /ledger_projection_mismatch/],
  ]) {
    test(`both reports reject additional bills with ${label}`, async () => {
      const f = await fixture(environment, []);
      const extra = await additional(f);
      await corrupt(f, extra.billId);
      await assert.rejects(aggregate(f), {code: 'failed-precondition', message: expected});
      await assert.rejects(detailed(f), {code: 'failed-precondition', message: expected});
    });
  }
}

module.exports = {billingV2ReportCases, detailedReportCases, additionalBillReportCases};

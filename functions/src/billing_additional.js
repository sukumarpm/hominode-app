const {requireNewBillGeneration} = require('./subscription_billing_guard');
// Additional bills are independent, explicitly authorized ad-hoc liabilities.
// Never share the recurring monthly bill identifier or alter V2 settlement paths.
const {createHash} = require('node:crypto');
const {FieldValue, Timestamp} = require('firebase-admin/firestore');
const {RegistrationError} = require('./register_resident');
const {requireOperationalAdmin, resolveFlatOccupant} = require('./resident_identity');
const {validateChargeLines} = require('./billing_batch');
const ledger = require('./billing_v2_ledger');
const {reserveRegisteredInvoiceNumber} = require('./invoice_numbering');
// Internal validators shared with V2 payment settlement; not Firebase callables.
const {historyFor, liability, verifyProjection} = require('./payment_v2');

const MAX_ACCOUNT_BILLS = 200;
const MAX_CREDIT_WRITES = 440;
const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December'];
const clean = value => typeof value === 'string' ? value.trim() : '';
const invalid = message => {throw new RegistrationError('invalid-argument', message);};
const validId = value => typeof value === 'string' && value.length > 0 &&
  Buffer.byteLength(value, 'utf8') <= 128 && value === value.trim() &&
  !value.includes('/') && !['.', '..'].includes(value) && !/^__.*__$/.test(value);
const digest = value => createHash('sha256').update(JSON.stringify(value)).digest('hex');

function additionalBillId(communityId, idempotencyKey) {
  return `additional_${digest([communityId, idempotencyKey])}`;
}

function validateRequest(raw) {
  const allowed = new Set(['communityId', 'flatId', 'billingPeriod', 'dueDate',
    'chargeLines', 'reason', 'idempotencyKey']);
  if (!raw || typeof raw !== 'object' || Array.isArray(raw) ||
      Object.keys(raw).some(key => !allowed.has(key))) invalid('Invalid additional bill request.');
  const communityId = clean(raw.communityId);
  const flatId = clean(raw.flatId);
  const idempotencyKey = clean(raw.idempotencyKey);
  if (!validId(communityId) || !validId(flatId) ||
      !/^[A-Za-z0-9_-]{8,128}$/.test(idempotencyKey)) invalid('Invalid bill scope or request identifier.');
  const billingPeriod = clean(raw.billingPeriod);
  if (!/^\d{4}-(0[1-9]|1[0-2])$/.test(billingPeriod) ||
      Number(billingPeriod.slice(0, 4)) < 2000 || Number(billingPeriod.slice(0, 4)) > 2100) {
    invalid('Select a valid billing month.');
  }
  const dueDate = clean(raw.dueDate);
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(dueDate);
  if (!match) invalid('Enter a valid due date.');
  const [year, month, day] = match.slice(1).map(Number);
  const parsed = new Date(Date.UTC(year, month - 1, day));
  if (parsed.getUTCFullYear() !== year || parsed.getUTCMonth() !== month - 1 ||
      parsed.getUTCDate() !== day) invalid('Enter a valid due date.');
  const reason = clean(raw.reason);
  if (!reason || reason.length > 500) invalid('An additional bill reason (1–500 characters) is required.');
  // Reuse the exact V2 category/label/paise validation, but write an ad_hoc
  // document compatible with the existing V1 bill projection and payment flow.
  const charges = validateChargeLines(raw.chargeLines);
  if (charges.amountMinor <= 0 || charges.amountMinor > 10000000000) {
    invalid('Additional bill amount must be greater than zero and within the allowed range.');
  }
  const chargeBreakdown = Object.fromEntries(charges.chargeLines.map(line =>
    [line.label, line.amountMinor / 100]));
  return {communityId, flatId, billingPeriod, dueDate, parsed, reason,
    idempotencyKey, chargeBreakdown, amountMinor: charges.amountMinor,
    chargeLines: charges.chargeLines};
}

function localDay(nowMs, timeZone) {
  const fields = Object.fromEntries(new Intl.DateTimeFormat('en-US', {timeZone,
    calendar: 'gregory', numberingSystem: 'latn', year: 'numeric', month: '2-digit', day: '2-digit'})
    .formatToParts(new Date(nowMs)).map(part => [part.type, part.value]));
  return `${fields.year.padStart(4, '0')}-${fields.month}-${fields.day}`;
}

// Shared immutable V2 ad_hoc terms; callers validate trusted scope and pricing.
function buildAdditionalBillTerms({amountMinor, billingPeriod, timeZone, dueDateKey, chargeLines}) {
  const charges = validateChargeLines(chargeLines);
  if (charges.amountMinor !== amountMinor || amountMinor <= 0) invalid('Invalid additional bill amount.');
  return {schemaVersion: 2, currency: 'INR', billingKind: 'ad_hoc', billingPeriod,
    amountMinor, paidAmountMinor: 0, creditAppliedMinor: 0, outstandingAmountMinor: amountMinor,
    currentRevisionId: 'revision_1', revisionNo: 1, timeZone, dueDateKey,
    chargeLines: charges.chargeLines};
}

async function createAdditionalBillCore({db, auth, data, now = Date.now}) {
  const input = validateRequest(data);
  const billId = additionalBillId(input.communityId, input.idempotencyKey);
  const billRef = db.collection('bills').doc(billId);
  const requestHash = digest([input.communityId, input.flatId, input.billingPeriod,
    input.dueDate, input.reason, input.chargeLines]);

  return db.runTransaction(async tx => {
    const actor = await requireOperationalAdmin(db, auth, input.communityId, tx);
    const existing = await tx.get(billRef);
    if (existing.exists) {
      if (existing.data().billingKind !== 'ad_hoc' ||
          existing.data().additionalRequestHash !== requestHash) {
        throw new RegistrationError('already-exists',
          'This additional bill request identifier was already used for different details.');
      }
      return {success: true, created: false, existing: true, billId,
        ...(typeof existing.data().invoiceNumber === 'string' && existing.data().invoiceNumber.trim()
          ? {invoiceNumber: existing.data().invoiceNumber.trim()} : {})};
    }

    await requireNewBillGeneration(db, tx, input.communityId, now());
    const flatSnapshot = await tx.get(db.collection('flats').doc(input.flatId));
    const flat = flatSnapshot.data();
    if (!flatSnapshot.exists || flat.communityId !== input.communityId ||
        flat.status !== 'occupied' || !validId(flat.buildingId)) {
      throw new RegistrationError('failed-precondition', 'Selected unit is not eligible for billing.');
    }
    const buildingSnapshot = await tx.get(db.collection('buildings').doc(flat.buildingId));
    if (!buildingSnapshot.exists || buildingSnapshot.data().communityId !== input.communityId) {
      throw new RegistrationError('failed-precondition', 'Unit building is not eligible for billing.');
    }
    let residentId;
    try {residentId = resolveFlatOccupant(flat).uid;} catch (_) {
      throw new RegistrationError('failed-precondition', 'Unit occupant assignment is ambiguous.');
    }
    if (!validId(residentId)) {
      throw new RegistrationError('failed-precondition', 'Unit has no approved occupant.');
    }
    const residentSnapshot = await tx.get(db.collection('users').doc(residentId));
    const resident = residentSnapshot.data();
    if (!residentSnapshot.exists || resident.uid !== residentId || resident.role !== 'resident' ||
        resident.isActive !== true || resident.approvalStatus !== 'approved' ||
        (resident.status != null && resident.status !== 'active') ||
        resident.communityId !== input.communityId || resident.flatId !== input.flatId ||
        resident.buildingId !== flat.buildingId) {
      throw new RegistrationError('failed-precondition', 'Unit occupant is not eligible for billing.');
    }
    const communityZone = clean(actor.community.timeZone);
    if (!communityZone) {
      throw new RegistrationError('failed-precondition',
        'Community timezone must be configured before issuing a V2 Additional Bill.');
    }
    try { new Intl.DateTimeFormat('en-US', {timeZone: communityZone}); }
    catch (_) { throw new RegistrationError('failed-precondition', 'Invalid community timezone.'); }
    const nowMs = now();
    if (!Number.isSafeInteger(nowMs) || nowMs < 0) {
      throw new RegistrationError('failed-precondition', 'Invalid trusted issuance time.');
    }
    const today = localDay(nowMs, communityZone);
    if (input.dueDate < today) {
      throw new RegistrationError('invalid-argument',
        'Additional Bill due date cannot precede the community-local current date.');
    }

    // V2 issuance and settlements must reconcile the same complete account
    // history, and contend on the same financial-account document.
    const scope = {communityId: input.communityId, residentId, currency: 'INR'};
    const history = await historyFor(db, tx, scope);
    const account = history.account;
    const accountRef = history.accountRef;
    const billSnapshot = await tx.get(db.collection('bills').where('schemaVersion', '==', 2)
      .where('communityId', '==', scope.communityId)
      .where('residentId', '==', scope.residentId).limit(MAX_ACCOUNT_BILLS + 1));
    const billDocs = billSnapshot.docs.filter(doc => doc.ref.path === `bills/${doc.id}`);
    if (billDocs.length > MAX_ACCOUNT_BILLS) {
      throw new RegistrationError('failed-precondition', 'Too many account bills for atomic credit issuance.');
    }
    const existingLiabilities = [];
    for (const doc of billDocs) {
      const checked = await verifyProjection(db, tx,
        await liability(db, tx, doc, scope), scope, history, nowMs);
      existingLiabilities.push(checked);
    }
    const availableCreditMinor = history.credits.availableCreditMinor;
    const liabilities = existingLiabilities.filter(entry => entry.outstandingAmountMinor > 0)
      .map(entry => ({...scope, billId: entry.billId, schemaVersion: 2,
        eligible: true, issued: true, outstandingAmountMinor: entry.outstandingAmountMinor,
        billingPeriod: entry.bill.billingPeriod, dueDateMs: entry.bill.dueDate.toMillis(),
        createdAtMs: entry.bill.createdAt.toMillis()}));
    liabilities.push({...scope, billId, schemaVersion: 2, eligible: true, issued: true,
      outstandingAmountMinor: input.amountMinor, billingPeriod: input.billingPeriod,
      dueDateMs: input.parsed.getTime(), createdAtMs: nowMs});
    const plan = ledger.planCreditApplications({...scope, availableCreditMinor, liabilities});
    const sourceId = `additional_issue_credit_${digest([input.communityId, billId])}`;
    const newCreditEvents = plan.applications.map(item => ledger.buildCreditEntry({...scope,
      eventType: 'applied', sourceType: 'credit_application', sourceId,
      billId: item.billId, amountMinor: item.amountMinor, createdAt: nowMs}));
    if (newCreditEvents.length + plan.applications.length + 7 > MAX_CREDIT_WRITES) {
      throw new RegistrationError('failed-precondition', 'Credit application exceeds atomic write limits.');
    }
    for (const event of newCreditEvents) {
      if ((await tx.get(db.collection('residentCreditEntries').doc(event.id))).exists) {
        throw new RegistrationError('failed-precondition', 'Immutable credit event collision.');
      }
    }
    if (history.residentCreditEntries.some(entry =>
      entry.sourceType === 'credit_application' && entry.sourceId === sourceId)) {
      throw new RegistrationError('failed-precondition', 'Unexpected existing credit application source.');
    }
    let nextCredits;
    try {
      nextCredits = ledger.summarizeCreditEntries({...scope,
        entries: [...history.residentCreditEntries, ...newCreditEvents]});
    } catch (_) {
      throw new RegistrationError('failed-precondition', 'Credit history requires reconciliation.');
    }
    if (nextCredits.availableCreditMinor !== plan.remainingCreditMinor) {
      throw new RegistrationError('failed-precondition', 'Credit application projection mismatch.');
    }
    const projections = new Map();
    for (const item of plan.applications) {
      const bill = item.billId === billId ? {amountMinor: input.amountMinor, dueDateKey: input.dueDate,
        timeZone: communityZone} : existingLiabilities.find(entry => entry.billId === item.billId)?.bill;
      if (!bill) throw new RegistrationError('failed-precondition', 'Credit target disappeared.');
      projections.set(item.billId, ledger.calculateBillProjection({
        amountMinor: bill.amountMinor, paidAmountMinor: history.payments.paidByBill[item.billId] || 0,
        creditAppliedMinor: nextCredits.creditAppliedByBill[item.billId] || 0,
        currency: 'INR', isOverdue: localDay(nowMs, bill.timeZone) > bill.dueDateKey,
      }));
    }
    const newBillProjection = projections.get(billId) || ledger.calculateBillProjection({
      amountMinor: input.amountMinor, paidAmountMinor: 0, creditAppliedMinor: 0,
      currency: 'INR', isOverdue: false,
    });
    const adminSnapshot = await tx.get(db.collection('admins').doc(actor.uid));
    const admin = adminSnapshot.data() || {};
    const month = MONTHS[Number(input.billingPeriod.slice(5)) - 1];
    const revisionId = 'revision_1';
    const issuedAt = Timestamp.fromMillis(nowMs);
    const due = Timestamp.fromDate(input.parsed);
    let invoiceReservation;
    try {
      invoiceReservation = await reserveRegisteredInvoiceNumber({
        db, transaction: tx, communityId: input.communityId,
        community: actor.community,
        year: Number(input.billingPeriod.slice(0, 4)),
      });
    } catch (error) {
      throw new RegistrationError('failed-precondition',
        error?.message || 'Official invoice number could not be reserved.');
    }
    const shared = buildAdditionalBillTerms({amountMinor: input.amountMinor,
      billingPeriod: input.billingPeriod, timeZone: communityZone,
      dueDateKey: input.dueDate, chargeLines: input.chargeLines});
    const billData = {
      ...shared, ...newBillProjection,
      invoiceNumber: invoiceReservation.number,
      billingKind: 'ad_hoc', billingPeriod: input.billingPeriod,
      additionalRequestHash: requestHash, additionalBillReason: input.reason,
      adminId: actor.uid, communityId: input.communityId,
      adminName: clean(admin.name), adminEmail: clean(admin.email),
      adminPhone: clean(admin.phone) || clean(admin.phoneNumber),
      organization: clean(admin.organization) || clean(actor.community.name),
      buildingId: flat.buildingId, flatId: input.flatId,
      flatLabel: clean(flat.flatLabel) || clean(flat.unitLabel) ||
        clean(flat.unitNumber) || clean(flat.flatNumber) || 'Unit label unavailable',
      residentId, residentName: clean(resident.name) || clean(resident.fullName) || 'Resident name unavailable',
      amount: input.amountMinor / 100, chargeBreakdown: input.chargeBreakdown,
      month, year: input.billingPeriod.slice(0, 4), type: 'combined', status: newBillProjection.status,
      dueDate: due, paidAt: null,
      createdAt: issuedAt, updatedAt: FieldValue.serverTimestamp(),
    };
    // Persist credit events and existing-bill projections atomically with
    // issuance. Always fence the account against concurrent V2 settlements.
    for (const event of newCreditEvents) {
      tx.create(db.collection('residentCreditEntries').doc(event.id), event);
    }
    for (const [targetId, projected] of projections) {
      if (targetId !== billId) tx.update(db.collection('bills').doc(targetId),
        {...projected, updatedAt: FieldValue.serverTimestamp()});
    }
    if (account) {
      tx.update(accountRef, {availableCreditMinor: nextCredits.availableCreditMinor,
        version: account.version + 1, updatedAt: nowMs});
    } else {
      tx.create(accountRef, ledger.buildResidentFinancialAccount({...scope, createdAt: nowMs}));
    }
    tx.set(invoiceReservation.counterRef, invoiceReservation.counterData);
    tx.create(billRef, billData);
    tx.create(db.collection(`bills/${billId}/revisions`).doc(revisionId), {
      ...shared, billId, revisionId, invoiceNumber: invoiceReservation.number,
      additionalRequestHash: requestHash, additionalBillReason: input.reason,
      communityId: input.communityId, flatId: input.flatId,
      buildingId: flat.buildingId, residentId,
      dueDate: due, createdAt: issuedAt,
    });
    return {success: true, created: true, existing: false, billId,
      invoiceNumber: invoiceReservation.number};
  });
}

module.exports = {createAdditionalBillCore, additionalBillId, buildAdditionalBillTerms};

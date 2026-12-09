'use strict';

const {createHash} = require('node:crypto');

// Invoice numbers belong to the issuing community. New issuance uses the
// immutable community document ID. Legacy code helpers remain for compatibility.
// Stored invoice numbers must never be regenerated when opening a PDF or paying.
function validateCommunityInvoiceCode(communityCode) {
  if (typeof communityCode !== 'string' || !/^[A-Z][A-Z0-9-]{1,19}$/.test(communityCode)) {
    throw new Error('Invalid registered community invoice code.');
  }
  return communityCode;
}

function invoiceNumber({communityCode, year, sequence}) {
  validateCommunityInvoiceCode(communityCode);
  if (!Number.isSafeInteger(year) || year < 2000 || year > 2100) {
    throw new Error('Invalid invoice year.');
  }
  if (!Number.isSafeInteger(sequence) || sequence < 1 || sequence > 999999) {
    throw new Error('Invalid invoice sequence.');
  }
  return `HN-${communityCode}-${year}-${String(sequence).padStart(6, '0')}`;
}

function invoiceCounterId(communityId, year) {
  if (typeof communityId !== 'string' || !communityId.trim() || communityId !== communityId.trim()) {
    throw new Error('Invalid community ID.');
  }
  if (!Number.isSafeInteger(year) || year < 2000 || year > 2100) {
    throw new Error('Invalid invoice year.');
  }
  return createHash('sha256').update(JSON.stringify([communityId, year])).digest('hex');
}

// Execute inside the *same Firestore transaction* that creates the issued bill.
// All caller transaction reads must complete before writing the counter or bill.
// The caller must verify that communityCode is a trusted, unique, immutable
// registered identifier, not a guess derived from a display name.
// This helper intentionally does not mutate or renumber existing invoices.
async function reserveInvoiceNumber({db, transaction, communityId, communityCode, year}) {
  const counterRef = db.collection('invoiceCounters').doc(invoiceCounterId(communityId, year));
  const snap = await transaction.get(counterRef);
  const previous = snap.exists ? snap.data() : null;
  if (previous && (previous.communityId !== communityId || previous.year !== year ||
      previous.communityCode !== communityCode)) {
    throw new Error('Invoice counter scope does not match registered community.');
  }
  const previousSequence = previous ? previous.lastSequence : 0;
  if (!Number.isSafeInteger(previousSequence) || previousSequence < 0 || previousSequence >= 999999) {
    throw new Error('Invoice sequence exhausted or invalid.');
  }
  const sequence = previousSequence + 1;
  const number = invoiceNumber({communityCode, year, sequence});
  // The caller commits this counter update with bill issuance after ALL reads.
  return {number, sequence, counterRef,
    counterData: {communityId, communityCode, year, lastSequence: sequence}};
}

// Historical export name retained for existing callers. New issuance uses the
// exact community document ID, never a slug, display name or registered code.
async function reserveRegisteredInvoiceNumber({db, transaction, communityId, year}) {
  if (typeof communityId !== 'string' || !/^[A-Za-z0-9][A-Za-z0-9_-]{0,79}$/.test(communityId)) {
    throw new Error('Invalid community document ID for invoice numbering.');
  }
  const counterRef = db.collection('invoiceCounters').doc(invoiceCounterId(communityId, year));
  const snap = await transaction.get(counterRef);
  const previous = snap.exists ? snap.data() : null;
  if (previous && (previous.communityId !== communityId || previous.year !== year)) {
    throw new Error('Invoice counter scope does not match community.');
  }
  const lastSequence = previous ? previous.lastSequence : 0;
  if (!Number.isSafeInteger(lastSequence) || lastSequence < 0 || lastSequence >= 999999) {
    throw new Error('Invoice sequence exhausted or invalid.');
  }
  // Old prefixes may equal a different community's document ID. Check the
  // stored invoice number before reserving it; never renumber issued bills.
  // New writers for the same document ID serialize on the existing counter.
  for (let sequence = lastSequence + 1; sequence <= Math.min(lastSequence + 100, 999999); sequence++) {
    const number = `HN-${communityId}-${year}-${String(sequence).padStart(6, '0')}`;
    const existing = await transaction.get(db.collection('bills').where('invoiceNumber', '==', number).limit(1));
    if (!existing.empty) continue;
    return {number, sequence, counterRef,
      counterData: {...(previous || {}), communityId, year, lastSequence: sequence}};
  }
  throw new Error('Invoice numbering requires reconciliation: no available sequence in the next 100 numbers.');
}

module.exports = {
  validateCommunityInvoiceCode,
  invoiceNumber,
  invoiceCounterId,
  reserveInvoiceNumber,
  reserveRegisteredInvoiceNumber,
};

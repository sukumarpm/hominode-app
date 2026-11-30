'use strict';

const {Timestamp} = require('firebase-admin/firestore');
const {createHash} = require('node:crypto');
const {RegistrationError} = require('./register_resident');
const {requireActiveSuperAdmin} = require('./tenant_management');
const {validateCommunityInvoiceCode} = require('./invoice_numbering');

const validCommunityId = value => typeof value === 'string' &&
  value.length > 0 && value.length <= 80 && value === value.trim() &&
  !value.includes('/') && !['.', '..'].includes(value);

function validateRegistrationRequest(data) {
  if (!data || typeof data !== 'object' || Array.isArray(data) ||
      Object.keys(data).some(key => !['communityId', 'communityCode'].includes(key))) {
    throw new RegistrationError('invalid-argument', 'Invalid community invoice-code registration request.');
  }
  if (!validCommunityId(data.communityId)) {
    throw new RegistrationError('invalid-argument', 'A valid community ID is required.');
  }
  if (!Object.hasOwn(data, 'communityCode')) return {communityId: data.communityId};
  let communityCode;
  try {
    communityCode = validateCommunityInvoiceCode(data.communityCode);
  } catch (_) {
    throw new RegistrationError('invalid-argument', 'A valid immutable community invoice code is required.');
  }
  return {communityId: data.communityId, communityCode};
}

async function generateCommunityCode(db, transaction, communityId, name) {
  if (typeof name !== 'string' || !name.trim()) {
    throw new RegistrationError('failed-precondition', 'Community name is required to generate an invoice code.');
  }
  const words = name.normalize('NFKD').replace(/\p{M}/gu, '').toUpperCase().match(/[A-Z]+/g) || [];
  const preferred = (words.map(word => word[0]).join('') + words.map(word => word.slice(1)).join('') + 'AAA').slice(0, 3);
  const space = 26 ** 3;
  // Names without Latin letters still produce a stable name-derived starting point.
  const start = words.length ? [...preferred].reduce((value, letter) => value * 26 + letter.charCodeAt(0) - 65, 0)
    : createHash('sha256').update(name.trim()).digest().readUInt32BE(0) % space;
  for (let offset = 0; offset < space; offset++) {
    const index = (start + offset) % space;
    const code = String.fromCharCode(65 + Math.floor(index / 676), 65 + Math.floor(index / 26) % 26, 65 + index % 26);
    const snapshot = await transaction.get(db.collection('communityInvoiceCodes').doc(code));
    if (!snapshot.exists) return code;
    if (snapshot.data()?.communityId === communityId) {
      throw new RegistrationError('failed-precondition', 'The invoice-code registry exists but this community is not registered to it.');
    }
  }
  throw new RegistrationError('resource-exhausted', 'No three-letter community invoice code is available.');
}

async function registerCommunityInvoiceCodeCore({db, auth, data, now = Date.now}) {
  const input = validateRegistrationRequest(data);
  await requireActiveSuperAdmin(db, auth);

  const communityRef = db.collection('communities').doc(input.communityId);

  return db.runTransaction(async transaction => {
    const communitySnapshot = await transaction.get(communityRef);
    if (!communitySnapshot.exists) {
      throw new RegistrationError('not-found', 'Community was not found.');
    }
    const community = communitySnapshot.data();
    let communityCode = input.communityCode;
    if (communityCode == null && community.communityCode != null) {
      try { communityCode = validateCommunityInvoiceCode(community.communityCode); }
      catch (_) { throw new RegistrationError('failed-precondition', 'The existing community invoice code is invalid.'); }
    }
    if (communityCode == null) {
      communityCode = await generateCommunityCode(db, transaction, input.communityId, community.name);
    }
    const registryRef = db.collection('communityInvoiceCodes').doc(communityCode);

    const registrySnapshot = await transaction.get(registryRef);
    if (community.communityCode == null && registrySnapshot.exists) {
      throw new RegistrationError(
        'failed-precondition',
        'The invoice-code registry exists but this community is not registered to it.',
      );
    }
    if (community.communityCode != null) {
      if (community.communityCode !== communityCode) {
        throw new RegistrationError('failed-precondition', 'This community already has an immutable invoice code.');
      }
      if (registrySnapshot.exists &&
          registrySnapshot.data()?.communityId !== input.communityId) {
        throw new RegistrationError('failed-precondition', 'The invoice-code registry is inconsistent.');
      }
      if (!registrySnapshot.exists) {
        throw new RegistrationError('failed-precondition', 'The registered invoice code is missing from the registry.');
      }
      if (registrySnapshot.data()?.communityCode !== communityCode ||
          registrySnapshot.data()?.schemaVersion !== 1) {
        throw new RegistrationError('failed-precondition', 'The invoice-code registry record is inconsistent.');
      }
      return {communityId: input.communityId, communityCode,
        registered: false, idempotent: true};
    }

    if (registrySnapshot.exists) {
      if (registrySnapshot.data()?.communityId === input.communityId &&
          registrySnapshot.data()?.communityCode === communityCode &&
          registrySnapshot.data()?.schemaVersion === 1) {
        const nowMs = now();
        transaction.update(communityRef, {
          communityCode,
          communityCodeRegisteredAt: Timestamp.fromMillis(nowMs),
          updatedAt: Timestamp.fromMillis(nowMs),
        });
        return {communityId: input.communityId, communityCode,
          registered: true, idempotent: true};
      }
      throw new RegistrationError('already-exists', 'This community invoice code is already registered.');
    }

    const registeredAt = Timestamp.fromMillis(now());
    transaction.set(registryRef, {
      schemaVersion: 1,
      communityId: input.communityId,
      communityCode,
      registeredAt,
    });
    transaction.update(communityRef, {
      communityCode,
      communityCodeRegisteredAt: registeredAt,
      updatedAt: registeredAt,
    });
    return {communityId: input.communityId, communityCode,
      registered: true, idempotent: false};
  });
}

module.exports = {
  validateRegistrationRequest,
  registerCommunityInvoiceCodeCore,
};

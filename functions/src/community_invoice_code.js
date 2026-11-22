'use strict';

const {Timestamp} = require('firebase-admin/firestore');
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
  let communityCode;
  try {
    communityCode = validateCommunityInvoiceCode(data.communityCode);
  } catch (_) {
    throw new RegistrationError('invalid-argument', 'A valid immutable community invoice code is required.');
  }
  return {communityId: data.communityId, communityCode};
}

async function registerCommunityInvoiceCodeCore({db, auth, data, now = Date.now}) {
  const input = validateRegistrationRequest(data);
  await requireActiveSuperAdmin(db, auth);

  const communityRef = db.collection('communities').doc(input.communityId);
  const registryRef = db.collection('communityInvoiceCodes').doc(input.communityCode);

  return db.runTransaction(async transaction => {
    const communitySnapshot = await transaction.get(communityRef);
    if (!communitySnapshot.exists) {
      throw new RegistrationError('not-found', 'Community was not found.');
    }
    const community = communitySnapshot.data();

    const registrySnapshot = await transaction.get(registryRef);
    if (community.communityCode == null && registrySnapshot.exists) {
      throw new RegistrationError(
        'failed-precondition',
        'The invoice-code registry exists but this community is not registered to it.',
      );
    }
    if (community.communityCode != null) {
      if (community.communityCode !== input.communityCode) {
        throw new RegistrationError('failed-precondition', 'This community already has an immutable invoice code.');
      }
      if (registrySnapshot.exists &&
          registrySnapshot.data()?.communityId !== input.communityId) {
        throw new RegistrationError('failed-precondition', 'The invoice-code registry is inconsistent.');
      }
      if (!registrySnapshot.exists) {
        throw new RegistrationError('failed-precondition', 'The registered invoice code is missing from the registry.');
      }
      if (registrySnapshot.data()?.communityCode !== input.communityCode ||
          registrySnapshot.data()?.schemaVersion !== 1) {
        throw new RegistrationError('failed-precondition', 'The invoice-code registry record is inconsistent.');
      }
      return {communityId: input.communityId, communityCode: input.communityCode,
        registered: false, idempotent: true};
    }

    if (registrySnapshot.exists) {
      if (registrySnapshot.data()?.communityId === input.communityId &&
          registrySnapshot.data()?.communityCode === input.communityCode &&
          registrySnapshot.data()?.schemaVersion === 1) {
        const nowMs = now();
        transaction.update(communityRef, {
          communityCode: input.communityCode,
          communityCodeRegisteredAt: Timestamp.fromMillis(nowMs),
          updatedAt: Timestamp.fromMillis(nowMs),
        });
        return {communityId: input.communityId, communityCode: input.communityCode,
          registered: true, idempotent: true};
      }
      throw new RegistrationError('already-exists', 'This community invoice code is already registered.');
    }

    const registeredAt = Timestamp.fromMillis(now());
    transaction.set(registryRef, {
      schemaVersion: 1,
      communityId: input.communityId,
      communityCode: input.communityCode,
      registeredAt,
    });
    transaction.update(communityRef, {
      communityCode: input.communityCode,
      communityCodeRegisteredAt: registeredAt,
      updatedAt: registeredAt,
    });
    return {communityId: input.communityId, communityCode: input.communityCode,
      registered: true, idempotent: false};
  });
}

module.exports = {
  validateRegistrationRequest,
  registerCommunityInvoiceCodeCore,
};

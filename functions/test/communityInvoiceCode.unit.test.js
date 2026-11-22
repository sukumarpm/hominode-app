'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {sosStore} = require('./helpers/sos_store');
const {registerCommunityInvoiceCodeCore} = require('../src/community_invoice_code');

const auth = {
  uid: 'super-1',
  token: {phone_number: '+15550000001', firebase: {sign_in_provider: 'phone'}},
};

function fixture() {
  const db = sosStore();
  db.values.set('admins/super-1', {
    uid: 'super-1', role: 'superAdmin', isActive: true, authorizedCommunityIds: [],
  });
  db.values.set('communities/GV', {
    name: 'Green Valley', slug: 'green-valley', isActive: true,
  });
  const run = (extra = {}) => registerCommunityInvoiceCodeCore({
    db,
    auth,
    data: {communityId: 'GV', communityCode: 'GV', ...extra},
  });
  return {db, run};
}

test('superAdmin registers a code and its one-community registry atomically', async () => {
  const f = fixture();
  const first = await f.run();
  assert.deepEqual(first, {
    communityId: 'GV', communityCode: 'GV', registered: true, idempotent: false,
  });
  assert.equal(f.db.values.get('communities/GV').communityCode, 'GV');
  assert.equal(f.db.values.get('communityInvoiceCodes/GV').communityId, 'GV');

  const retry = await f.run();
  assert.equal(retry.idempotent, true);
  assert.equal(retry.registered, false);
});

test('concurrent registration of the same code rejects the second community', async () => {
  const f = fixture();
  f.db.values.set('communities/BV', {
    name: 'Blue Valley', slug: 'blue-valley', isActive: true,
  });
  const one = registerCommunityInvoiceCodeCore({
    db: f.db, auth, data: {communityId: 'GV', communityCode: 'BLUE'},
  });
  const two = registerCommunityInvoiceCodeCore({
    db: f.db, auth, data: {communityId: 'BV', communityCode: 'BLUE'},
  });
  const results = await Promise.allSettled([one, two]);
  assert.equal(results.filter(result => result.status === 'fulfilled').length, 1);
  assert.equal(results.filter(result =>
    result.status === 'rejected' && result.reason.code === 'failed-precondition').length, 1);
});

test('existing community remains unchanged until explicit registration', async () => {
  const f = fixture();
  const community = f.db.values.get('communities/GV');
  assert.equal(Object.hasOwn(community, 'communityCode'), false);
  await f.run();
  assert.equal(f.db.values.get('communities/GV').communityCode, 'GV');
});

test('fail-closed registry consistency rejects existing registry without backfill', async () => {
  const f = fixture();
  f.db.values.set('communityInvoiceCodes/GV', {
    schemaVersion: 1,
    communityId: 'GV',
    communityCode: 'GV',
  });
  await assert.rejects(f.run(), {code: 'failed-precondition'});
  assert.equal(Object.hasOwn(f.db.values.get('communities/GV'), 'communityCode'), false);
  assert.equal(f.db.values.get('communityInvoiceCodes/GV').communityId, 'GV');
});

test('a registered code cannot be reassigned or changed', async () => {
  const f = fixture();
  await f.run();
  await assert.rejects(f.run({communityCode: 'GV-2'}), {
    code: 'failed-precondition',
  });
  f.db.values.set('communities/BV', {
    name: 'Blue Valley', slug: 'blue-valley', isActive: true,
  });
  await assert.rejects(registerCommunityInvoiceCodeCore({
    db: f.db,
    auth,
    data: {communityId: 'BV', communityCode: 'GV'},
  }), {code: 'failed-precondition'});
  assert.equal(f.db.values.get('communityInvoiceCodes/GV').communityId, 'GV');
});

test('invalid codes, missing communities and non-superAdmins are rejected', async () => {
  const f = fixture();
  await assert.rejects(f.run({communityCode: 'gv'}), {code: 'invalid-argument'});
  await assert.rejects(registerCommunityInvoiceCodeCore({
    db: f.db,
    auth,
    data: {communityId: 'MISSING', communityCode: 'MISS'},
  }), {code: 'not-found'});

  f.db.values.set('admins/super-1', {
    uid: 'super-1', role: 'admin', isActive: true,
  });
  await assert.rejects(f.run(), {code: 'permission-denied'});
});

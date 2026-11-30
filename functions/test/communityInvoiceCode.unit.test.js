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

const autoRegister = (f, communityId = 'GV', actor = auth) => registerCommunityInvoiceCodeCore({
  db: f.db, auth: actor, data: {communityId},
});
const reserve = (f, code, communityId = 'OTHER') => f.db.values.set(`communityInvoiceCodes/${code}`, {
  schemaVersion: 1, communityId, communityCode: code,
});

test('omitted code derives three uppercase initials from the stored community name', async () => {
  const f = fixture();
  f.db.values.get('communities/GV').name = 'Green Valley Heights';
  const value = await autoRegister(f);
  assert.deepEqual(value, {communityId: 'GV', communityCode: 'GVH', registered: true, idempotent: false});
  assert.equal(f.db.values.get('communities/GV').communityCode, 'GVH');
  assert.equal(f.db.values.get('communityInvoiceCodes/GVH').communityId, 'GV');
  assert.equal(f.db.values.get('communityInvoiceCodes/GVH').schemaVersion, 1);
});

test('two-word names use their initials followed by another name letter', async () => {
  assert.equal((await autoRegister(fixture())).communityCode, 'GVR');
});

test('collisions choose the next available three-letter code deterministically without replacing reservations', async () => {
  for (let repeat = 0; repeat < 2; repeat++) {
    const f = fixture();
    reserve(f, 'GVR'); reserve(f, 'GVS');
    const before = new Map(f.db.values);
    assert.equal((await autoRegister(f)).communityCode, 'GVT');
    for (const code of ['GVR', 'GVS']) {
      assert.deepEqual(f.db.values.get(`communityInvoiceCodes/${code}`), before.get(`communityInvoiceCodes/${code}`));
    }
  }
});

test('collision search wraps from ZZZ to AAA', async () => {
  const f = fixture();
  f.db.values.get('communities/GV').name = 'Zebra Zebra Zebra';
  reserve(f, 'ZZZ');
  assert.equal((await autoRegister(f)).communityCode, 'AAA');
});

test('concurrent communities with the same name receive distinct reserved codes', async () => {
  const f = fixture();
  f.db.values.set('communities/SECOND', {name: 'Green Valley', isActive: true});
  const values = await Promise.all([autoRegister(f), autoRegister(f, 'SECOND')]);
  assert.deepEqual(values.map(value => value.communityCode).sort(), ['GVR', 'GVS']);
  for (const value of values) {
    assert.equal(f.db.values.get(`communities/${value.communityId}`).communityCode, value.communityCode);
    assert.equal(f.db.values.get(`communityInvoiceCodes/${value.communityCode}`).communityId, value.communityId);
  }
});

test('concurrent retries for one community preserve one code even after its name changes', async () => {
  const f = fixture();
  const values = await Promise.all([autoRegister(f), autoRegister(f)]);
  assert.equal(values[0].communityCode, values[1].communityCode);
  assert.equal(values[1].idempotent, true);
  f.db.values.get('communities/GV').name = 'Renamed Community';
  assert.equal((await autoRegister(f)).communityCode, 'GVR');
});

test('automatic registration preserves existing explicit codes and issued invoices byte-for-byte', async () => {
  const f = fixture();
  await f.run({communityCode: 'GV-OLD'});
  f.db.values.set('bills/issued', {invoiceNumber: 'HN-GV-OLD-2026-000001', communityId: 'GV'});
  f.db.values.set('invoiceCounters/existing', {lastSequence: 1, communityCode: 'GV-OLD'});
  const before = new Map(f.db.values);
  const value = await autoRegister(f);
  assert.equal(value.communityCode, 'GV-OLD');
  assert.equal(value.idempotent, true);
  assert.deepEqual(f.db.values, before);
});

test('explicit code validation remains unchanged, including null and empty supplied codes', async () => {
  for (const communityCode of [null, undefined, '', 'ab', 'A', 'A_B']) {
    const f = fixture();
    await assert.rejects(f.run({communityCode}), {code: 'invalid-argument'});
    assert.equal(f.db.values.has('communityInvoiceCodes/GVR'), false);
  }
  const f = fixture();
  assert.equal((await f.run({communityCode: 'LONG-LEGACY-42'})).communityCode, 'LONG-LEGACY-42');
});

test('accented, single-word and non-Latin names generate deterministic A-Z codes', async () => {
  for (const name of ['Orchid', 'Café Jardín', '住宅社区', 'A']) {
    const codes = [];
    for (let repeat = 0; repeat < 2; repeat++) {
      const f = fixture();
      f.db.values.get('communities/GV').name = name;
      codes.push((await autoRegister(f)).communityCode);
    }
    assert.match(codes[0], /^[A-Z]{3}$/);
    assert.equal(codes[0], codes[1]);
  }
});

test('missing names fail closed for automatic registration but explicit codes still work', async () => {
  for (const name of [undefined, null, '', '   ']) {
    const f = fixture();
    f.db.values.get('communities/GV').name = name;
    const before = new Map(f.db.values);
    await assert.rejects(autoRegister(f), {code: 'failed-precondition'});
    assert.deepEqual(f.db.values, before);
    assert.equal((await f.run()).communityCode, 'GV');
  }
});

test('automatic retries reject inconsistent existing registration without backfill', async () => {
  const f = fixture();
  reserve(f, 'GVR', 'GV');
  const before = new Map(f.db.values);
  await assert.rejects(autoRegister(f), {code: 'failed-precondition'});
  assert.deepEqual(f.db.values, before);
  f.db.values.get('communities/GV').communityCode = 'OLD';
  await assert.rejects(autoRegister(f), {code: 'failed-precondition'});
  assert.equal(f.db.values.has('communityInvoiceCodes/OLD'), false);
});

test('automatic registration preserves Super Admin and Phone Auth requirements', async () => {
  const f = fixture();
  const before = new Map(f.db.values);
  await assert.rejects(autoRegister(f, 'GV', null), {code: 'unauthenticated'});
  await assert.rejects(autoRegister(f, 'GV', {uid: auth.uid}), {code: 'unauthenticated'});
  for (const patch of [{role: 'admin'}, {role: 'resident'}, {isActive: false}, {uid: 'other'}]) {
    f.db.values.set('admins/super-1', {...before.get('admins/super-1'), ...patch});
    await assert.rejects(autoRegister(f), {code: 'permission-denied'});
  }
  assert.equal(f.db.values.has('communityInvoiceCodes/GVR'), false);
});

test('exhausted three-letter namespace fails without writing or overwriting codes', async () => {
  const f = fixture();
  for (let i = 0; i < 26 ** 3; i++) {
    reserve(f, String.fromCharCode(65 + Math.floor(i / 676), 65 + Math.floor(i / 26) % 26, 65 + i % 26));
  }
  const before = new Map(f.db.values);
  await assert.rejects(autoRegister(f), {code: 'resource-exhausted'});
  assert.deepEqual(f.db.values, before);
});

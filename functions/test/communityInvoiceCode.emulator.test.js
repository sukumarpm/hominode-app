'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {initializeApp, deleteApp} = require('firebase-admin/app');
const {getFirestore} = require('firebase-admin/firestore');
const {registerCommunityInvoiceCodeCore} = require('../src/community_invoice_code');

const enabled = !!process.env.FIRESTORE_EMULATOR_HOST;
const projectId = 'demo-hominode-invoice-registration';
const auth = {uid: 'super-1', token: {phone_number: '+15550000001', firebase: {sign_in_provider: 'phone'}}};
let app, db;
test.before(() => {
  if (!enabled) return;
  app = initializeApp({projectId}, 'invoice-registration-tests');
  db = getFirestore(app);
});
test.after(async () => {if (app) await deleteApp(app);});
test.beforeEach(async () => {
  if (!enabled) return;
  const response = await fetch(`http://${process.env.FIRESTORE_EMULATOR_HOST}/emulator/v1/projects/${projectId}/databases/(default)/documents`, {method: 'DELETE'});
  assert.equal(response.ok, true);
  await db.doc('admins/super-1').set({uid: auth.uid, role: 'superAdmin', isActive: true});
  await Promise.all(['ONE', 'TWO'].map(id => db.doc(`communities/${id}`).set({name: 'Green Valley Heights'})));
});
const register = communityId => registerCommunityInvoiceCodeCore({db, auth, data: {communityId}});

test('concurrent automatic registrations reserve distinct codes atomically', {skip: !enabled}, async () => {
  const values = await Promise.all([register('ONE'), register('TWO')]);
  assert.deepEqual(values.map(value => value.communityCode).sort(), ['GVH', 'GVI']);
  for (const value of values) {
    const community = (await db.doc(`communities/${value.communityId}`).get()).data();
    const registry = (await db.doc(`communityInvoiceCodes/${value.communityCode}`).get()).data();
    assert.equal(community.communityCode, value.communityCode);
    assert.equal(registry.communityId, value.communityId);
    assert.equal(registry.communityCode, value.communityCode);
    assert.equal(registry.schemaVersion, 1);
  }
});

test('concurrent retries of one community keep one immutable reservation', {skip: !enabled}, async () => {
  const values = await Promise.all([register('ONE'), register('ONE')]);
  assert.equal(values[0].communityCode, 'GVH');
  assert.equal(values[1].communityCode, 'GVH');
  assert.equal(values.filter(value => value.registered).length, 1);
  assert.equal((await db.collection('communityInvoiceCodes').get()).size, 1);
});

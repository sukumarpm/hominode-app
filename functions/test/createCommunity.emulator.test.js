const test = require("node:test");
const assert = require("node:assert/strict");
const {initializeApp, getApps} = require("firebase-admin/app");
const {getFirestore} = require("firebase-admin/firestore");
const {createCommunityCore} = require("../src/create_community");
const {registerCommunityInvoiceCodeCore} = require("../src/community_invoice_code");

const enabled = Boolean(process.env.FIRESTORE_EMULATOR_HOST);

test("community creation and retry are atomic and idempotent", {skip: !enabled}, async () => {
  if (!getApps().length) initializeApp({projectId: "demo-hominode"});
  const db = getFirestore();
  const suffix = `${Date.now()}${Math.random().toString(16).slice(2)}`.toUpperCase();
  const uid = `admin-${suffix}`;
  const communityId = `GV-${suffix}`;
  await db.collection("admins").doc(uid).set({uid, phoneNumber: "+919876543210", role: "superAdmin", isActive: true, authorizedCommunityIds: []});
  const slug = `green-valley-${suffix.toLowerCase()}`;
  const request = {db, auth: {uid, token: {phone_number: "+919876543210", firebase: {sign_in_provider: "phone"}}}, data: {communityId, name: "Green Valley", slug, timeZone: "Asia/Kolkata"}};
  const first = await createCommunityCore(request);
  const retry = await createCommunityCore(request);
  assert.equal(first.idempotent, false);
  assert.equal(retry.idempotent, true);
  const community = (await db.collection("communities").doc(communityId).get()).data();
  const admin = (await db.collection("admins").doc(uid).get()).data();
  assert.equal(community.createdBy, uid);
  assert.deepEqual(admin.authorizedCommunityIds, []);
});

test("conflicting existing community is rejected", {skip: !enabled}, async () => {
  if (!getApps().length) initializeApp({projectId: "demo-hominode"});
  const db = getFirestore();
  const suffix = `${Date.now()}${Math.random().toString(16).slice(2)}`.toUpperCase();
  const uid = `admin-${suffix}`;
  const communityId = `GV-${suffix}`;
  await db.collection("admins").doc(uid).set({uid, role: "superAdmin", isActive: true, authorizedCommunityIds: []});
  await db.collection("communities").doc(communityId).set({name: "Existing", slug: "existing", isActive: true, createdBy: "another-admin"});
  await assert.rejects(() => createCommunityCore({db, auth: {uid, token: {phone_number: "+919876543210", firebase: {sign_in_provider: "phone"}}}, data: {communityId, name: "Green Valley", slug: `green-valley-${suffix.toLowerCase()}`, timeZone: "Asia/Kolkata"}}), {code: "already-exists"});
});

test("community creation registers a new code atomically and retries unchanged", {skip: !enabled}, async () => {
  if (!getApps().length) initializeApp({projectId: "demo-hominode"});
  const db = getFirestore();
  const suffix = `${Date.now()}${Math.random().toString(16).slice(2)}`.toUpperCase();
  const uid = `admin-code-${suffix}`;
  const communityId = `CODE-${suffix}`;
  const code = `C${suffix.replace(/[^A-Z0-9]/g, "").slice(0, 18)}`;
  await db.collection("admins").doc(uid).set({uid, role: "superAdmin", isActive: true, authorizedCommunityIds: []});
  const data = {communityId, name: "Coded Community", slug: `coded-${suffix.toLowerCase()}`, timeZone: "Asia/Kolkata", communityCode: code};
  const auth = {uid, token: {phone_number: "+919876543211", firebase: {sign_in_provider: "phone"}}};
  const first = await createCommunityCore({db, auth, data});
  const retry = await createCommunityCore({db, auth, data});
  assert.equal(first.idempotent, false);
  assert.equal(retry.idempotent, true);
  assert.equal((await db.collection("communities").doc(communityId).get()).data().communityCode, code);
  assert.equal((await db.collection("communityInvoiceCodes").doc(code).get()).data().communityId, communityId);
});

test("concurrent registration reserves exactly one community and retries are idempotent", {skip: !enabled}, async () => {
  if (!getApps().length) initializeApp({projectId: "demo-hominode"});
  const db = getFirestore();
  const suffix = `${Date.now()}${Math.random().toString(16).slice(2)}`.toUpperCase();
  const uid = `admin-register-${suffix}`;
  await db.collection("admins").doc(uid).set({uid, role: "superAdmin", isActive: true, authorizedCommunityIds: []});
  const auth = {uid, token: {phone_number: "+919876543212", firebase: {sign_in_provider: "phone"}}};
  const communityA = `REG-A-${suffix}`;
  const communityB = `REG-B-${suffix}`;
  await db.collection("communities").doc(communityA).set({name: "A", slug: `a-${suffix}`, isActive: true});
  await db.collection("communities").doc(communityB).set({name: "B", slug: `b-${suffix}`, isActive: true});
  const code = `R${suffix.replace(/[^A-Z0-9]/g, "").slice(0, 18)}`;

  const registrations = await Promise.allSettled([
    registerCommunityInvoiceCodeCore({
      db, auth, data: {communityId: communityA, communityCode: code},
    }),
    registerCommunityInvoiceCodeCore({
      db, auth, data: {communityId: communityB, communityCode: code},
    }),
  ]);
  const successful = registrations.filter(result => result.status === "fulfilled");
  const losing = registrations.filter(result => result.status === "rejected");
  assert.equal(successful.length, 1);
  assert.equal(losing.length, 1);
  assert.equal(losing[0].reason.code, "failed-precondition");

  const winningId = successful[0].value.communityId;
  const losingId = winningId === communityA ? communityB : communityA;
  const winningCommunity = (await db.collection("communities").doc(winningId).get()).data();
  const losingCommunity = (await db.collection("communities").doc(losingId).get()).data();
  const registry = (await db.collection("communityInvoiceCodes").doc(code).get()).data();

  assert.equal(winningCommunity.communityCode, code);
  assert.equal(registry.communityId, winningId);
  assert.equal(registry.communityCode, code);
  assert.equal(losingCommunity.communityCode, undefined);

  const beforeLosingUpdate = {...losingCommunity};
  await assert.rejects(registerCommunityInvoiceCodeCore({
    db, auth, data: {communityId: losingId, communityCode: code},
  }), {code: "failed-precondition"});
  assert.deepEqual((await db.collection("communities").doc(losingId).get()).data(), beforeLosingUpdate);
  assert.equal((await db.collection("communityInvoiceCodes").doc(code).get()).data().communityId, winningId);

  const retry = await registerCommunityInvoiceCodeCore({
    db, auth, data: {communityId: winningId, communityCode: code},
  });
  assert.equal(retry.idempotent, true);
  assert.equal(retry.registered, false);
  assert.equal((await db.collection("communities").doc(winningId).get()).data().communityCode, code);
});

test("existing communities without codes remain compatible and cannot be assigned through create", {skip: !enabled}, async () => {
  if (!getApps().length) initializeApp({projectId: "demo-hominode"});
  const db = getFirestore();
  const suffix = `${Date.now()}${Math.random().toString(16).slice(2)}`.toUpperCase();
  const uid = `admin-legacy-${suffix}`;
  await db.collection("admins").doc(uid).set({uid, role: "superAdmin", isActive: true, authorizedCommunityIds: []});
  const communityId = `LEGACY-${suffix}`;
  await db.collection("communities").doc(communityId).set({
    name: "Legacy Community", slug: `legacy-${suffix.toLowerCase()}`,
    websitePath: `legacy-${suffix.toLowerCase()}`, timeZone: "Asia/Kolkata",
    isActive: true, createdBy: uid,
  });
  const auth = {uid, token: {phone_number: "+919876543213", firebase: {sign_in_provider: "phone"}}};
  await assert.rejects(createCommunityCore({
    db,
    auth,
    data: {
      communityId, name: "Legacy Community", slug: `legacy-${suffix.toLowerCase()}`,
      timeZone: "Asia/Kolkata", communityCode: `L${suffix.replace(/[^A-Z0-9]/g, "").slice(0, 18)}`,
    },
  }), {code: "failed-precondition"});
  assert.equal((await db.collection("communities").doc(communityId).get()).data().communityCode, undefined);
});

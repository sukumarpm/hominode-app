const test = require("node:test");
const fs = require("node:fs");
const path = require("node:path");
const {
  assertFails,
  assertSucceeds,
  initializeTestEnvironment,
} = require("@firebase/rules-unit-testing");
const assert = require("node:assert/strict");
const {
  Timestamp, collection, query: firestoreQuery, where,
  getDocsFromServer, getCountFromServer,
} = require("firebase/firestore");

const enabled = Boolean(process.env.FIRESTORE_EMULATOR_HOST);

test("commercial Events access follows canonical plans and tenant scope", {skip: !enabled}, async () => {
  const env = await initializeTestEnvironment({
    projectId: "demo-hominode-events",
    firestore: {
      host: "127.0.0.1",
      port: Number(process.env.FIRESTORE_EMULATOR_HOST.split(":").pop()),
      rules: fs.readFileSync(path.join(__dirname, "../../firestore.rules"), "utf8"),
    },
  });
  const phone = "+639170000000";
  const db = uid => env.authenticatedContext(uid, {
    phone_number: phone, firebase: {sign_in_provider: "phone"},
  }).firestore();
  const past = Timestamp.fromMillis(Date.now() - 86400000);
  const future = Timestamp.fromMillis(Date.now() + 86400000);
  const premium = {schemaVersion: 2, planId: "premium", status: "active", startsAt: past, endsAt: future};
  const seed = entries => env.withSecurityRulesDisabled(async context => {
    const firestore = context.firestore();
    const batch = firestore.batch();
    for (const [p, value] of Object.entries(entries)) {
      batch.set(firestore.doc(p), value);
    }
    await batch.commit();
  });
  const query = (uid, communityId) => firestoreQuery(
    collection(db(uid), "events_announcements"),
    where("communityId", "==", communityId),
    where("type", "==", "event"),
  );
  const event = (uid, id) => db(uid).collection("events_announcements").doc(id);
  const legacy = (uid, id) => db(uid).collection("events").doc(id);

  try {
    await env.clearFirestore();
    const fixtures = {
      "subscriptionPlans/plus": {features: {events: true}},
      // There is intentionally no legacy subscriptionPlans/premium.
      "subscriptions/a": premium,
      "subscriptions/b": {...premium, planId: "essential"},
    };
    for (const c of ["a", "b"]) {
      fixtures[`communities/${c}`] = {isActive: true};
      fixtures[`buildings/b-${c}`] = {communityId: c};
      fixtures[`flats/f-${c}`] = {communityId: c, buildingId: `b-${c}`};
      fixtures[`users/r-${c}`] = {
        uid: `r-${c}`, phoneNumber: phone, role: "resident",
        isActive: true, approvalStatus: "approved", residentType: "owner",
        ownershipType: "owner", communityId: c,
        buildingId: `b-${c}`, flatId: `f-${c}`,
      };
      fixtures[`admins/admin-${c}`] = {
        uid: `admin-${c}`, phoneNumber: phone, role: "admin",
        isActive: true, authorizedCommunityIds: [c],
      };
      fixtures[`events_announcements/event-${c}`] = {
        communityId: c, type: "event", title: "Event",
      };
      fixtures[`events_announcements/announcement-${c}`] = {
        communityId: c, type: "announcement", title: "Announcement",
      };
      fixtures[`events/event-${c}`] = {communityId: c, title: "Legacy event"};
    }
    await seed(fixtures);
    await assertSucceeds(getDocsFromServer(query("r-a", "a")));
    const count = await assertSucceeds(getCountFromServer(query("r-a", "a")));
    assert.equal(count.data().count, 1);
    await assertSucceeds(event("r-a", "event-a").get());
    await assertSucceeds(legacy("r-a", "event-a").get());
    await assertSucceeds(event("admin-a", "new-event").set({communityId: "a", type: "event"}));
    await assertFails(getDocsFromServer(query("r-b", "a")));
    await assertFails(event("r-b", "event-a").get());
    await assertFails(getDocsFromServer(query("r-b", "b")));
    await assertFails(event("admin-b", "new-event-b").set({communityId: "b", type: "event"}));
    await assertSucceeds(event("r-b", "announcement-b").get());

    for (const subscription of [
      {...premium, planId: "promotional"},
      {...premium, planId: "plus"},
      {...premium, status: "suspended"},
      {...premium, status: "expired"},
      {...premium, status: "cancelled"},
      {...premium, status: "trial"},
      {...premium, startsAt: future},
      {...premium, endsAt: "invalid"},
    ]) {
      await seed({"subscriptions/a": subscription});
      await assertFails(getDocsFromServer(query("r-a", "a")));
      await assertFails(event("r-a", "event-a").get());
      await assertFails(legacy("r-a", "event-a").get());
      await assertSucceeds(event("r-a", "announcement-a").get());
    }

    // Active v2 contracts keep existing feature access after contract end.
    await seed({"subscriptions/a": {...premium, startsAt: Timestamp.fromMillis(past.toMillis() - 86400000), endsAt: past}});
    await assertSucceeds(getDocsFromServer(query("r-a", "a")));
    // Legacy Plus retains its previous document-based entitlement/expiry.
    await seed({"subscriptions/a": {planId: "plus", status: "active", startsAt: past, endsAt: future}});
    await assertSucceeds(getDocsFromServer(query("r-a", "a")));
    await seed({"subscriptions/a": {planId: "plus", status: "active", endsAt: past}});
    await assertFails(getDocsFromServer(query("r-a", "a")));
  } finally {
    await env.cleanup();
  }
});

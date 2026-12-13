"use strict";

// One-time controlled QA migration. No callable, global flag, or rule changes.
// Run from functions/: node scripts/migrate-green-wave-commercial.js
// Apply only after verifying deployed resolver compatibility:
// node scripts/migrate-green-wave-commercial.js --apply --verified-deployment
// Roll back only before any subsequent subscription edits:
// node scripts/migrate-green-wave-commercial.js --rollback
const {initializeApp, applicationDefault, deleteApp} = require("firebase-admin/app");
const {getFirestore, Timestamp} = require("firebase-admin/firestore");
const {isDeepStrictEqual} = require("node:util");
const {buildCommercialRecord, commercialPaymentState} = require("../src/subscription_commercial_record");

const PROJECT = "hominode-prod";
const COMMUNITY = "GREEN-WAVE";
const MIGRATION = "green-wave-premium-qa-v1";
const OPERATOR = "maintenance:" + MIGRATION;
function check(ok, message) { if (!ok) throw new Error("ABORT: " + message); }

async function main() {
  const args = process.argv.slice(2);
  const apply = args.length === 2 && args.includes("--apply") && args.includes("--verified-deployment");
  const rollback = args.length === 1 && args[0] === "--rollback";
  check(apply || rollback || args.length === 0 || (args.length === 1 && args[0] === "--dry-run"),
    "Use --dry-run, --apply --verified-deployment, or --rollback.");
  check(!process.env.FIRESTORE_EMULATOR_HOST && !process.env.FIREBASE_AUTH_EMULATOR_HOST,
    "Emulator overrides are not allowed.");
  const app = initializeApp({projectId: PROJECT, credential: applicationDefault()});
  try {
    const db = getFirestore(app);
    const ref = db.collection("subscriptions").doc(COMMUNITY);
    // Native Firestore backup preserves timestamps and all original fields.
    const backupRef = ref.collection("maintenanceBackups").doc(MIGRATION);
    const eventRef = db.collection("subscriptionEvents").doc();
    const result = await db.runTransaction(async tx => {
      const [snapshot, backup, community] = await Promise.all([
        tx.get(ref), tx.get(backupRef), tx.get(db.collection("communities").doc(COMMUNITY)),
      ]);
      check(community.exists && snapshot.exists, "Community or subscription missing.");
      const previous = snapshot.data();
      check(previous.communityId === COMMUNITY, "Subscription community mismatch.");
      const now = Timestamp.now();
      if (rollback) {
        check(backup.exists && backup.data().state === "applied", "No applied backup.");
        const saved = backup.data();
        check(isDeepStrictEqual(previous, saved.migrated), "Subscription changed since migration; manual review required.");
        tx.set(ref, saved.original);
        tx.update(backupRef, {state: "rolled_back", rolledBackAt: now});
        tx.create(eventRef, {communityId: COMMUNITY, subscriptionId: COMMUNITY,
          type: "qa_commercial_migration_rolled_back", actorRole: "maintenance",
          migrationId: MIGRATION, createdAt: now});
        return {mode: "ROLLBACK", restored: saved.original};
      }
      check(!backup.exists, "Migration backup already exists; refusing repeat migration.");
      check(previous.schemaVersion === 1 && previous.planId === "plus" &&
        previous.status === "active" && previous.endsAt === null, "Unexpected legacy subscription.");
      const pricing = await tx.get(db.collection("subscriptionConfiguration").doc("commercialPricing"));
      check(pricing.exists, "Central commercial pricing is not configured.");
      const record = buildCommercialRecord({planId: "premium", startsAtMs: now.toMillis(),
        capacityOverrides: {}, discountBps: 10000, paymentSchedule: "yearly"}, pricing.data());
      const payment = commercialPaymentState(record, now.toMillis());
      check(record.price.totalMinor === 0 && !payment.restrictNewBills &&
        !payment.restrictNewPaidFacilityBookings && Object.values(record.limits).every(v => v === null),
        "Unexpected payment restrictions or capacity defaults.");
      const migrated = {...record, communityId: COMMUNITY, status: "active",
        startsAt: Timestamp.fromMillis(record.startsAtMs), endsAt: Timestamp.fromMillis(record.endsAtMs),
        createdAt: previous.createdAt, createdBy: previous.createdBy,
        updatedAt: now, updatedBy: OPERATOR};
      if (apply) {
        tx.create(backupRef, {original: previous, migrated, state: "applied", createdAt: now});
        tx.set(ref, migrated);
        tx.create(eventRef, {communityId: COMMUNITY, subscriptionId: COMMUNITY,
          type: "qa_commercial_migration", actorRole: "maintenance", migrationId: MIGRATION,
          previous, current: migrated, schemaVersion: 2, createdAt: now});
      }
      return {mode: apply ? "APPLIED" : "DRY RUN", project: PROJECT, community: COMMUNITY,
        backupPath: backupRef.path, previous, proposed: migrated, payment};
    });
    console.log(JSON.stringify(result, null, 2));
  } finally { await deleteApp(app); }
}
main().catch(error => { console.error(error.message); process.exitCode = 1; });

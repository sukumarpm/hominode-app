const test = require("node:test");
const fs = require("node:fs");
const path = require("node:path");
const {
  assertFails,
  assertSucceeds,
  initializeTestEnvironment,
} = require("@firebase/rules-unit-testing");

const enabled = Boolean(process.env.FIRESTORE_EMULATOR_HOST);
const testPhoneNumber = "+14155550111";
let env;

test.before(async () => {
  if (!enabled) return;
  env = await initializeTestEnvironment({
    projectId: "demo-hominode-parking-rules-p1",
    firestore: {
      host: "127.0.0.1",
      port: Number(process.env.FIRESTORE_EMULATOR_HOST.split(":").pop()),
      rules: fs.readFileSync(path.join(__dirname, "../../firestore.rules"), "utf8"),
    },
  });

  await env.withSecurityRulesDisabled(async (context) => {
    const db = context.firestore();
    const seededAt = new Date();
    await Promise.all([
      db.collection("communities").doc("community-a").set({isActive: true}),
      db.collection("buildings").doc("building-a").set({
        buildingId: "building-a",
        communityId: "community-a",
        isActive: true,
      }),
      db.collection("flats").doc("flat-a").set({
        communityId: "community-a",
        buildingId: "building-a",
        status: "occupied",
        residentUserId: "resident-a",
      }),
      db.collection("admins").doc("admin-a").set({
        uid: "admin-a",
        role: "admin",
        isActive: true,
        phoneNumber: testPhoneNumber,
        authorizedCommunityIds: ["community-a"],
      }),
      db.collection("users").doc("resident-a").set({
        uid: "resident-a",
        role: "resident",
        isActive: true,
        approvalStatus: "approved",
        status: "active",
        phoneNumber: testPhoneNumber,
        residentType: "owner",
        ownershipType: "owner",
        identityVerified: false,
        identityVerificationStatus: "not_required",
        communityId: "community-a",
        buildingId: "building-a",
        flatId: "flat-a",
      }),
      db.collection("parkingSlots").doc("slot-a").set({
        slotNumber: "A-01",
        slotType: "Car",
        buildingId: "building-a",
        communityId: "community-a",
        status: "vacant",
        allocationStatus: "unassigned",
        vehicleId: null,
        userId: null,
        residentUserId: null,
        createdAt: seededAt,
        updatedAt: seededAt,
      }),
    ]);
  });
});

test.after(async () => {
  if (env) await env.cleanup();
});

function dbFor(uid) {
  return env.authenticatedContext(uid, {
    phone_number: testPhoneNumber,
    firebase: {sign_in_provider: "phone"},
  }).firestore();
}

test("direct parkingSlots writes are denied to admin and resident clients", {skip: !enabled}, async () => {
  const adminDb = dbFor("admin-a");
  const residentDb = dbFor("resident-a");

  await assertSucceeds(adminDb.collection("parkingSlots").doc("slot-a").get());
  await assertSucceeds(residentDb.collection("parkingSlots").doc("slot-a").get());

  await assertFails(
    adminDb.collection("parkingSlots").doc("slot-new").set({
      slotNumber: "A-02",
      communityId: "community-a",
    }),
  );
  await assertFails(
    adminDb.collection("parkingSlots").doc("slot-a").update({
      allocationStatus: "assigned",
      allocatedFlatId: "flat-a",
    }),
  );
  await assertFails(adminDb.collection("parkingSlots").doc("slot-a").delete());

  await assertFails(
    residentDb.collection("parkingSlots").doc("slot-a").update({
      allocationStatus: "assigned",
    }),
  );
});

test("allocation index collections cannot be modified by clients", {skip: !enabled}, async () => {
  const adminDb = dbFor("admin-a");
  const residentDb = dbFor("resident-a");

  await assertFails(
    adminDb.collection("parkingFlatAllocations").doc("community-a__flat-a").set({
      communityId: "community-a",
      flatId: "flat-a",
      slotIds: ["slot-a"],
    }),
  );
  await assertFails(
    adminDb.collection("parkingVehicleSlotIndex").doc("community-a__vehicle-a").set({
      communityId: "community-a",
      vehicleId: "vehicle-a",
      slotId: "slot-a",
    }),
  );
  await assertFails(
    residentDb.collection("parkingFlatAllocations").doc("community-a__flat-a").set({
      communityId: "community-a",
      flatId: "flat-a",
      slotIds: ["slot-a"],
    }),
  );
});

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
      db.collection("communities").doc("community-b").set({isActive: true}),
      db.collection("buildings").doc("building-a").set({
        buildingId: "building-a",
        communityId: "community-a",
        isActive: true,
      }),
      db.collection("buildings").doc("building-b").set({
        buildingId: "building-b",
        communityId: "community-b",
        isActive: true,
      }),
      db.collection("flats").doc("flat-a").set({
        communityId: "community-a",
        buildingId: "building-a",
        status: "occupied",
        residentUserId: "resident-a",
      }),
      db.collection("flats").doc("flat-b").set({
        communityId: "community-a",
        buildingId: "building-a",
        status: "occupied",
        residentUserId: "resident-b",
      }),
      db.collection("flats").doc("flat-c").set({
        communityId: "community-b",
        buildingId: "building-b",
        status: "occupied",
        residentUserId: "resident-c",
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
      db.collection("users").doc("resident-a2").set({
        uid: "resident-a2",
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
      db.collection("users").doc("resident-b").set({
        uid: "resident-b",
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
        flatId: "flat-b",
      }),
      db.collection("users").doc("resident-c").set({
        uid: "resident-c",
        role: "resident",
        isActive: true,
        approvalStatus: "approved",
        status: "active",
        phoneNumber: testPhoneNumber,
        residentType: "owner",
        ownershipType: "owner",
        identityVerified: false,
        identityVerificationStatus: "not_required",
        communityId: "community-b",
        buildingId: "building-b",
        flatId: "flat-c",
      }),
      db.collection("parkingSlots").doc("slot-a").set({
        slotNumber: "A-01",
        slotType: "Car",
        buildingId: "building-a",
        communityId: "community-a",
        status: "occupied",
        allocationStatus: "assigned",
        allocatedFlatId: "flat-a",
        allocatedBuildingId: "building-a",
        allocatedUnitLabel: "N014",
        vehicleId: "vehicle-a",
        vehicleNumber: "TN01AB1234",
        userId: "resident-a",
        residentUserId: "resident-a",
        createdAt: seededAt,
        updatedAt: seededAt,
      }),
      db.collection("parkingSlots").doc("slot-b").set({
        slotNumber: "A-02",
        slotType: "Car",
        buildingId: "building-a",
        communityId: "community-a",
        status: "occupied",
        allocationStatus: "assigned",
        allocatedFlatId: "flat-b",
        allocatedBuildingId: "building-a",
        allocatedUnitLabel: "N015",
        vehicleId: null,
        vehicleNumber: null,
        userId: "resident-b",
        residentUserId: "resident-b",
        createdAt: seededAt,
        updatedAt: seededAt,
      }),
      db.collection("parkingSlots").doc("slot-legacy").set({
        slotNumber: "A-03",
        slotType: "Scooter",
        buildingId: "building-a",
        communityId: "community-a",
        status: "occupied",
        allocationStatus: null,
        flatId: "flat-a",
        vehicleId: null,
        vehicleNumber: null,
        userId: "resident-a",
        residentUserId: "resident-a",
        createdAt: seededAt,
        updatedAt: seededAt,
      }),
      db.collection("parkingSlots").doc("slot-unassigned").set({
        slotNumber: "A-04",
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
      db.collection("parkingSlots").doc("slot-c").set({
        slotNumber: "B-01",
        slotType: "Car",
        buildingId: "building-b",
        communityId: "community-b",
        status: "occupied",
        allocationStatus: "assigned",
        allocatedFlatId: "flat-c",
        allocatedBuildingId: "building-b",
        allocatedUnitLabel: "B-11",
        vehicleId: null,
        userId: "resident-c",
        residentUserId: "resident-c",
        createdAt: seededAt,
        updatedAt: seededAt,
      }),
      db.collection("vehicles").doc("vehicle-a").set({
        userId: "resident-a",
        communityId: "community-a",
        vehicleType: "Car",
        vehicleNumber: "TN01AB1234",
      }),
      db.collection("vehicles").doc("vehicle-free").set({
        userId: "resident-a",
        communityId: "community-a",
        vehicleType: "Car",
        vehicleNumber: "TN01AB9999",
      }),
      db.collection("parkingVehicleSlotIndex").doc("community-a__vehicle-a").set({
        communityId: "community-a",
        vehicleId: "vehicle-a",
        slotId: "slot-a",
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

test("residents can read only flat-scoped parking allocations", {skip: !enabled}, async () => {
  const residentFlatA = dbFor("resident-a");
  const residentFlatAHousehold = dbFor("resident-a2");
  const residentFlatB = dbFor("resident-b");
  const residentCommunityB = dbFor("resident-c");

  await assertSucceeds(residentFlatA.collection("parkingSlots").doc("slot-a").get());
  await assertSucceeds(residentFlatA.collection("parkingSlots").doc("slot-legacy").get());
  await assertSucceeds(residentFlatAHousehold.collection("parkingSlots").doc("slot-a").get());

  await assertFails(residentFlatA.collection("parkingSlots").doc("slot-b").get());
  await assertFails(residentFlatA.collection("parkingSlots").doc("slot-unassigned").get());
  await assertFails(residentCommunityB.collection("parkingSlots").doc("slot-a").get());
  await assertFails(residentFlatB.collection("parkingSlots").doc("slot-a").get());

  await assertSucceeds(
    residentFlatA
      .collection("parkingSlots")
      .where("communityId", "==", "community-a")
      .where("allocatedFlatId", "==", "flat-a")
      .get(),
  );
  await assertSucceeds(
    residentFlatA
      .collection("parkingSlots")
      .where("communityId", "==", "community-a")
      .where("flatId", "==", "flat-a")
      .get(),
  );
  await assertFails(
    residentFlatA
      .collection("parkingSlots")
      .where("communityId", "==", "community-a")
      .get(),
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

test("vehicles associated with parking cannot be deleted by clients", {skip: !enabled}, async () => {
  const adminDb = dbFor("admin-a");
  const residentDb = dbFor("resident-a");
  const otherResidentDb = dbFor("resident-b");

  await assertFails(residentDb.collection("vehicles").doc("vehicle-a").delete());
  await assertFails(adminDb.collection("vehicles").doc("vehicle-a").delete());
  await assertFails(otherResidentDb.collection("vehicles").doc("vehicle-free").delete());
  await assertSucceeds(residentDb.collection("vehicles").doc("vehicle-free").delete());
});


test('associated vehicle identity and category cannot change through resident or Admin updates', {skip: !enabled}, async () => {
  const residentDb = env.authenticatedContext('resident-a', {phone_number:testPhoneNumber,firebase:{sign_in_provider:'phone'}}).firestore();
  const adminDb = env.authenticatedContext('admin-a', {phone_number:testPhoneNumber,firebase:{sign_in_provider:'phone'}}).firestore();
  await assertFails(residentDb.collection('vehicles').doc('vehicle-a').update({vehicleType:'Bike'}));
  await assertFails(residentDb.collection('vehicles').doc('vehicle-a').update({vehicleNumber:'CHANGED'}));
  await assertFails(adminDb.collection('vehicles').doc('vehicle-a').update({communityId:'community-b'}));
  await assertFails(adminDb.collection('vehicles').doc('vehicle-a').update({userId:'resident-b',flatId:'flat-b'}));
  await assertSucceeds(residentDb.collection('vehicles').doc('vehicle-a').update({color:'Silver'}));
});

test('unassociated vehicle edits remain available and unsafe legacy deletion fails closed', {skip: !enabled}, async () => {
  await env.withSecurityRulesDisabled(async c=>{
    await c.firestore().collection('vehicles').doc('vehicle-edit-free').set({communityId:'community-a',userId:'resident-a',vehicleType:'Car',vehicleNumber:'FREE'});
    await c.firestore().collection('vehicles').doc('vehicle-no-community').set({userId:'resident-a',vehicleType:'Car',vehicleNumber:'LEGACY'});
  });
  const db=env.authenticatedContext('resident-a',{phone_number:testPhoneNumber,firebase:{sign_in_provider:'phone'}}).firestore();
  await assertSucceeds(db.collection('vehicles').doc('vehicle-edit-free').update({vehicleType:'Bike',vehicleNumber:'UPDATED'}));
  await assertFails(db.collection('vehicles').doc('vehicle-no-community').delete());
});

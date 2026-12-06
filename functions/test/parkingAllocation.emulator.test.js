const test = require("node:test");
const assert = require("node:assert/strict");
const {randomUUID} = require("node:crypto");
const {initializeApp, getApps} = require("firebase-admin/app");
const {getFirestore} = require("firebase-admin/firestore");

const {
  createParkingSlotCore,
  updateParkingSlotMetadataCore,
  deleteParkingSlotCore,
  allocateParkingSlotCore: allocateAdminCore,
  unallocateParkingSlotCore,
  setParkingSlotVehicleAssociationCore,
} = require("../src/parking_allocation");

const enabled = Boolean(process.env.FIRESTORE_EMULATOR_HOST);
let app;
let db;
let phoneSequence = 7000;

function phoneAuth(uid, phoneNumber) {
  return {
    uid,
    token: {
      phone_number: phoneNumber,
      firebase: {sign_in_provider: "phone"},
    },
  };
}

function nextPhone() {
  return `+1415555${phoneSequence++}`;
}

async function seedFixture({maxSlotsPerFlat} = {}) {
  const suffix = randomUUID();
  const communityId = `parking-community-${suffix}`;
  const buildingId = `parking-building-${suffix}`;
  const flatAId = `parking-flat-a-${suffix}`;
  const flatBId = `parking-flat-b-${suffix}`;
  const adminUid = `parking-admin-${suffix}`;
  const residentAUid = `parking-resident-a-${suffix}`;
  const residentBUid = `parking-resident-b-${suffix}`;

  const adminAuth = phoneAuth(adminUid, nextPhone());
  const residentAuth = phoneAuth(residentAUid, nextPhone());

  await Promise.all([
    db.collection("communities").doc(communityId).set({
      isActive: true,
      ...(maxSlotsPerFlat == null ? {} : {parkingSettings: {maxSlotsPerFlat}}),
    }),
    db.collection("admins").doc(adminUid).set({
      uid: adminUid,
      role: "admin",
      isActive: true,
      authorizedCommunityIds: [communityId],
    }),
    db.collection("buildings").doc(buildingId).set({
      buildingId,
      communityId,
      name: "Alpha",
      isActive: true,
    }),
    db.collection("flats").doc(flatAId).set({
      communityId,
      buildingId,
      status: "occupied",
      flatLabel: "A-101",
      residentUserId: residentAUid,
    }),
    db.collection("flats").doc(flatBId).set({
      communityId,
      buildingId,
      status: "occupied",
      flatLabel: "A-102",
      residentUserId: residentBUid,
    }),
    db.collection("users").doc(residentAUid).set({
      uid: residentAUid,
      role: "resident",
      communityId,
      flatId: flatAId,
      unitId: flatAId,
      isActive: true,
      approvalStatus: "approved",
      status: "active",
    }),
    db.collection("users").doc(residentBUid).set({
      uid: residentBUid,
      role: "resident",
      communityId,
      flatId: flatBId,
      unitId: flatBId,
      isActive: true,
      approvalStatus: "approved",
      status: "active",
    }),
  ]);

  const slot1 = await createParkingSlotCore({
    db,
    auth: adminAuth,
    data: {
      slotNumber: "C-01",
      slotType: "Car",
      buildingId,
    },
  });
  const slot2 = await createParkingSlotCore({
    db,
    auth: adminAuth,
    data: {
      slotNumber: "C-02",
      slotType: "Car",
      buildingId,
    },
  });
  const slot3 = await createParkingSlotCore({
    db,
    auth: adminAuth,
    data: {
      slotNumber: "C-03",
      slotType: "Car",
      buildingId,
    },
  });

  await Promise.all([residentAUid, residentBUid].map(uid => db.collection("users").doc(uid).set({buildingId,phoneNumber:residentAuth.token.phone_number,residentType:"owner",ownershipType:"owner"},{merge:true})));
  const vehicleA1 = `vehicle-a1-${suffix}`;
  const vehicleA2 = `vehicle-a2-${suffix}`;
  const vehicleB1 = `vehicle-b1-${suffix}`;

  await Promise.all([
    db.collection("vehicles").doc(vehicleA1).set({
      communityId,
      userId: residentAUid,
      vehicleNumber: "TN01AA1001",
      vehicleType: "Car",
    }),
    db.collection("vehicles").doc(vehicleA2).set({
      communityId,
      userId: residentAUid,
      vehicleNumber: "TN01AA1002",
      vehicleType: "Car",
    }),
    db.collection("vehicles").doc(vehicleB1).set({
      communityId,
      userId: residentBUid,
      vehicleNumber: "TN01BB1001",
      vehicleType: "Car",
    }),
  ]);

  return {
    communityId,
    buildingId,
    flatAId,
    flatBId,
    adminAuth,
    residentAuth,
    slotIds: [slot1.slotId, slot2.slotId, slot3.slotId],
    vehicleA1,
    vehicleA2,
    vehicleB1,
    residentAUid,
    residentBUid,
  };
}

test.before(async () => {
  if (!enabled) return;
  if (!getApps().length) {
    app = initializeApp({projectId: "demo-hominode-parking-phase-p1"});
  } else {
    app = getApps()[0];
  }
  db = getFirestore(app);
});

test("first and second slot allocations succeed for one flat", {skip: !enabled}, async () => {
  const fixture = await seedFixture();
  await allocateParkingSlotCore({
    db,
    auth: fixture.adminAuth,
    data: {
      slotId: fixture.slotIds[0],
      flatId: fixture.flatAId,
      vehicleId: fixture.vehicleA1,
    },
  });
  await allocateParkingSlotCore({
    db,
    auth: fixture.adminAuth,
    data: {
      slotId: fixture.slotIds[1],
      flatId: fixture.flatAId,
    },
  });

  const [slot1, slot2] = await Promise.all([
    db.collection("parkingSlots").doc(fixture.slotIds[0]).get(),
    db.collection("parkingSlots").doc(fixture.slotIds[1]).get(),
  ]);
  assert.equal(slot1.data().allocationStatus, "assigned");
  assert.equal(slot2.data().allocationStatus, "assigned");
  assert.equal(slot1.data().allocatedFlatId, fixture.flatAId);
  assert.equal(slot2.data().allocatedFlatId, fixture.flatAId);
});

test("parking slot metadata update succeeds for admin", {skip: !enabled}, async () => {
  const fixture = await seedFixture();
  await updateParkingSlotMetadataCore({
    db,
    auth: fixture.adminAuth,
    data: {
      slotId: fixture.slotIds[0],
      slotNumber: "C-010",
      slotType: "Car",
      notes: "Near elevator",
    },
  });

  const slot = await db.collection("parkingSlots").doc(fixture.slotIds[0]).get();
  assert.equal(slot.data().slotNumber, "C-010");
  assert.equal(slot.data().slotType, "Car");
  assert.equal(slot.data().slotCategory, "Car");
  assert.equal(slot.data().notes, "Near elevator");
});

test("slot metadata update rejects duplicate slot numbers within building", {skip: !enabled}, async () => {
  const fixture = await seedFixture();

  await assert.rejects(
    () => updateParkingSlotMetadataCore({
      db,
      auth: fixture.adminAuth,
      data: {
        slotId: fixture.slotIds[1],
        slotNumber: "C-01",
      },
    }),
    {code: "already-exists"},
  );
});

test("third slot allocation is rejected by default flat limit", {skip: !enabled}, async () => {
  const fixture = await seedFixture();
  for (const [index, vehicleId] of [[0, fixture.vehicleA1], [1, fixture.vehicleA2]]) {
    await allocateParkingSlotCore({
      db,
      auth: fixture.adminAuth,
      data: {
        slotId: fixture.slotIds[index],
        flatId: fixture.flatAId,
        vehicleId,
      },
    });
  }

  await assert.rejects(
    () => allocateParkingSlotCore({
      db,
      auth: fixture.adminAuth,
      data: {
        slotId: fixture.slotIds[2],
        flatId: fixture.flatAId,
      },
    }),
    {code: "failed-precondition"},
  );
});

test("legacy assigned slots count toward flat limit even without allocation index", {skip: !enabled}, async () => {
  const fixture = await seedFixture();
  await Promise.all([
    db.collection("parkingSlots").doc(fixture.slotIds[0]).set({
      status: "occupied",
      flatId: fixture.flatAId,
      allocatedFlatId: null,
      allocationStatus: null,
      vehicleId: fixture.vehicleA1,
      userId: fixture.residentAUid,
      residentUserId: fixture.residentAUid,
      updatedAt: new Date(),
    }, {merge: true}),
    db.collection("parkingSlots").doc(fixture.slotIds[1]).set({
      status: "occupied",
      flatId: fixture.flatAId,
      allocatedFlatId: null,
      allocationStatus: null,
      vehicleId: fixture.vehicleA2,
      userId: fixture.residentAUid,
      residentUserId: fixture.residentAUid,
      updatedAt: new Date(),
    }, {merge: true}),
  ]);
  const flatIndexId = `${fixture.communityId}__${fixture.flatAId}`;
  await db.collection("parkingFlatAllocations").doc(flatIndexId).delete().catch(() => undefined);

  await assert.rejects(
    () => allocateParkingSlotCore({
      db,
      auth: fixture.adminAuth,
      data: {
        slotId: fixture.slotIds[2],
        flatId: fixture.flatAId,
      },
    }),
    {code: "failed-precondition"},
  );
});

test("duplicate slot allocation to a different flat is rejected", {skip: !enabled}, async () => {
  const fixture = await seedFixture();
  await allocateParkingSlotCore({
    db,
    auth: fixture.adminAuth,
    data: {
      slotId: fixture.slotIds[0],
      flatId: fixture.flatAId,
      vehicleId: fixture.vehicleA1,
    },
  });

  await assert.rejects(
    () => allocateParkingSlotCore({
      db,
      auth: fixture.adminAuth,
      data: {
        slotId: fixture.slotIds[0],
        flatId: fixture.flatBId,
        vehicleId: fixture.vehicleB1,
      },
    }),
    {code: "already-exists"},
  );
});

test("metadata update cannot make assigned slot vehicle-incompatible", {skip: !enabled}, async () => {
  const fixture = await seedFixture();
  await allocateParkingSlotCore({
    db,
    auth: fixture.adminAuth,
    data: {
      slotId: fixture.slotIds[0],
      flatId: fixture.flatAId,
      vehicleId: fixture.vehicleA1,
    },
  });

  await assert.rejects(
    () => updateParkingSlotMetadataCore({
      db,
      auth: fixture.adminAuth,
      data: {
        slotId: fixture.slotIds[0],
        slotType: "Two Wheeler",
      },
    }),
    {code: "failed-precondition"},
  );
});

test("duplicate vehicle association across two slots is rejected", {skip: !enabled}, async () => {
  const fixture = await seedFixture();
  await allocateParkingSlotCore({
    db,
    auth: fixture.adminAuth,
    data: {
      slotId: fixture.slotIds[0],
      flatId: fixture.flatAId,
      vehicleId: fixture.vehicleA1,
    },
  });
  await allocateParkingSlotCore({
    db,
    auth: fixture.adminAuth,
    data: {
      slotId: fixture.slotIds[1],
      flatId: fixture.flatAId,
      vehicleId: fixture.vehicleA2,
    },
  });

  await assert.rejects(
    () => setParkingSlotVehicleAssociationCore({
      db,
      auth: fixture.residentAuth,
      data: {
        slotId: fixture.slotIds[1],
        vehicleId: fixture.vehicleA1,
      },
    }),
    {code: "already-exists"},
  );
});

test("legacy assigned vehicle cannot bypass uniqueness without vehicle index", {skip: !enabled}, async () => {
  const fixture = await seedFixture();
  await db.collection("parkingSlots").doc(fixture.slotIds[0]).set({
    status: "occupied",
    flatId: fixture.flatAId,
    allocatedFlatId: null,
    allocationStatus: null,
    vehicleId: fixture.vehicleA1,
    userId: fixture.residentAUid,
    residentUserId: fixture.residentAUid,
    updatedAt: new Date(),
  }, {merge: true});
  const vehicleIndexId = `${fixture.communityId}__${fixture.vehicleA1}`;
  await db.collection("parkingVehicleSlotIndex").doc(vehicleIndexId).delete().catch(() => undefined);

  await allocateParkingSlotCore({
    db,
    auth: fixture.adminAuth,
    data: {
      slotId: fixture.slotIds[1],
      flatId: fixture.flatAId,
      vehicleId: fixture.vehicleA2,
    },
  });

  await assert.rejects(
    () => setParkingSlotVehicleAssociationCore({
      db,
      auth: fixture.residentAuth,
      data: {
        slotId: fixture.slotIds[1],
        vehicleId: fixture.vehicleA1,
      },
    }),
    {code: "already-exists"},
  );
});

test("allocation without a vehicle succeeds", {skip: !enabled}, async () => {
  const fixture = await seedFixture();
  await allocateParkingSlotCore({
    db,
    auth: fixture.adminAuth,
    data: {
      slotId: fixture.slotIds[0],
      flatId: fixture.flatAId,
    },
  });
  const slot = await db.collection("parkingSlots").doc(fixture.slotIds[0]).get();
  assert.equal(slot.data().allocationStatus, "assigned");
  assert.equal(slot.data().vehicleId, null);
});

test("cross-community and unauthorized allocations are rejected", {skip: !enabled}, async () => {
  const fixture = await seedFixture();

  await assert.rejects(
    () => allocateParkingSlotCore({
      db,
      auth: fixture.residentAuth,
      data: {
        slotId: fixture.slotIds[0],
        flatId: fixture.flatAId,
      },
    }),
    {code: "permission-denied"},
  );

  const foreignSuffix = randomUUID();
  const foreignCommunityId = `parking-community-foreign-${foreignSuffix}`;
  const foreignBuildingId = `parking-building-foreign-${foreignSuffix}`;
  const foreignFlatId = `parking-flat-foreign-${foreignSuffix}`;
  await Promise.all([
    db.collection("communities").doc(foreignCommunityId).set({isActive: true}),
    db.collection("buildings").doc(foreignBuildingId).set({
      buildingId: foreignBuildingId,
      communityId: foreignCommunityId,
      name: "Foreign",
    }),
    db.collection("flats").doc(foreignFlatId).set({
      communityId: foreignCommunityId,
      buildingId: foreignBuildingId,
      status: "vacant",
      flatLabel: "B-101",
    }),
  ]);

  await assert.rejects(
    () => allocateParkingSlotCore({
      db,
      auth: fixture.adminAuth,
      data: {
        slotId: fixture.slotIds[0],
        flatId: foreignFlatId,
      },
    }),
    {code: "permission-denied"},
  );
});

test("all callable allocation mutations enforce admin authorization", {skip: !enabled}, async () => {
  const fixture = await seedFixture();

  await assert.rejects(
    () => createParkingSlotCore({
      db,
      auth: fixture.residentAuth,
      data: {
        slotNumber: "C-99",
        slotType: "Car",
        buildingId: fixture.buildingId,
      },
    }),
    {code: "permission-denied"},
  );

  await allocateParkingSlotCore({
    db,
    auth: fixture.adminAuth,
    data: {
      slotId: fixture.slotIds[0],
      flatId: fixture.flatAId,
      vehicleId: fixture.vehicleA1,
    },
  });

  await assert.rejects(
    () => unallocateParkingSlotCore({
      db,
      auth: fixture.residentAuth,
      data: {slotId: fixture.slotIds[0]},
    }),
    {code: "permission-denied"},
  );

  await assert.rejects(
    () => setParkingSlotVehicleAssociationCore({
      db,
      auth: fixture.adminAuth,
      data: {
        slotId: fixture.slotIds[0],
        vehicleId: fixture.vehicleA2,
      },
    }),
    {code: "permission-denied"},
  );

  await assert.rejects(
    () => updateParkingSlotMetadataCore({
      db,
      auth: fixture.residentAuth,
      data: {
        slotId: fixture.slotIds[0],
        notes: "resident cannot update metadata",
      },
    }),
    {code: "permission-denied"},
  );

  await assert.rejects(
    () => deleteParkingSlotCore({
      db,
      auth: fixture.residentAuth,
      data: {
        slotId: fixture.slotIds[2],
      },
    }),
    {code: "permission-denied"},
  );
});

test("unallocation allows subsequent reallocation", {skip: !enabled}, async () => {
  const fixture = await seedFixture();
  await allocateParkingSlotCore({
    db,
    auth: fixture.adminAuth,
    data: {
      slotId: fixture.slotIds[0],
      flatId: fixture.flatAId,
      vehicleId: fixture.vehicleA1,
    },
  });

  await unallocateParkingSlotCore({
    db,
    auth: fixture.adminAuth,
    data: {slotId: fixture.slotIds[0]},
  });

  await allocateParkingSlotCore({
    db,
    auth: fixture.adminAuth,
    data: {
      slotId: fixture.slotIds[0],
      flatId: fixture.flatBId,
      vehicleId: fixture.vehicleB1,
    },
  });

  const slot = await db.collection("parkingSlots").doc(fixture.slotIds[0]).get();
  assert.equal(slot.data().allocationStatus, "assigned");
  assert.equal(slot.data().allocatedFlatId, fixture.flatBId);
  assert.equal(slot.data().vehicleId, fixture.vehicleB1);
});

test("legacy Bike/Scooter records are treated as Two Wheeler", {skip: !enabled}, async () => {
  const fixture = await seedFixture();
  const legacySlotId = `legacy-slot-${randomUUID()}`;
  const legacyVehicleId = `legacy-vehicle-${randomUUID()}`;

  await Promise.all([
    db.collection("parkingSlots").doc(legacySlotId).set({
      slotNumber: "TW-01",
      slotType: "Bike",
      buildingId: fixture.buildingId,
      communityId: fixture.communityId,
      status: "vacant",
      allocationStatus: "unassigned",
      vehicleId: null,
      userId: null,
      createdAt: new Date(),
      updatedAt: new Date(),
    }),
    db.collection("vehicles").doc(legacyVehicleId).set({
      communityId: fixture.communityId,
      userId: fixture.residentAUid,
      type: "Scooter",
      plateNumber: "TN09XY7788",
    }),
  ]);

  await allocateParkingSlotCore({
    db,
    auth: fixture.adminAuth,
    data: {
      slotId: legacySlotId,
      flatId: fixture.flatAId,
      vehicleId: legacyVehicleId,
    },
  });

  const slot = await db.collection("parkingSlots").doc(legacySlotId).get();
  assert.equal(slot.data().allocationStatus, "assigned");
  assert.equal(slot.data().slotType, "Two Wheeler");
  assert.equal(slot.data().vehicleId, legacyVehicleId);
});

test("assigned slot deletion is rejected until unassigned", {skip: !enabled}, async () => {
  const fixture = await seedFixture();
  await allocateParkingSlotCore({
    db,
    auth: fixture.adminAuth,
    data: {
      slotId: fixture.slotIds[0],
      flatId: fixture.flatAId,
      vehicleId: fixture.vehicleA1,
    },
  });

  await assert.rejects(
    () => deleteParkingSlotCore({
      db,
      auth: fixture.adminAuth,
      data: {
        slotId: fixture.slotIds[0],
      },
    }),
    {code: "failed-precondition"},
  );
});

test("unassigned slot deletion succeeds", {skip: !enabled}, async () => {
  const fixture = await seedFixture();
  await deleteParkingSlotCore({
    db,
    auth: fixture.adminAuth,
    data: {
      slotId: fixture.slotIds[2],
    },
  });
  const slot = await db.collection("parkingSlots").doc(fixture.slotIds[2]).get();
  assert.equal(slot.exists, false);
});

test("ambiguous flat ownership is rejected instead of inferred", {skip: !enabled}, async () => {
  const fixture = await seedFixture();
  await db.collection("flats").doc(fixture.flatAId).set({
    residentUserId: fixture.residentAUid,
    residentIds: [fixture.residentBUid],
  }, {merge: true});

  await assert.rejects(
    () => allocateParkingSlotCore({
      db,
      auth: fixture.adminAuth,
      data: {
        slotId: fixture.slotIds[0],
        flatId: fixture.flatAId,
        vehicleId: fixture.vehicleA1,
      },
    }),
    {code: "failed-precondition"},
  );
});

test("concurrent allocation cannot exceed flat limit", {skip: !enabled}, async () => {
  const fixture = await seedFixture({maxSlotsPerFlat: 1});
  const [first, second] = await Promise.allSettled([
    allocateParkingSlotCore({
      db,
      auth: fixture.adminAuth,
      data: {
        slotId: fixture.slotIds[0],
        flatId: fixture.flatAId,
      },
    }),
    allocateParkingSlotCore({
      db,
      auth: fixture.adminAuth,
      data: {
        slotId: fixture.slotIds[1],
        flatId: fixture.flatAId,
      },
    }),
  ]);

  const fulfilled = [first, second].filter((result) => result.status === "fulfilled");
  const rejected = [first, second].filter((result) => result.status === "rejected");
  assert.equal(fulfilled.length, 1);
  assert.equal(rejected.length, 1);
  assert.equal(rejected[0].reason?.code, "failed-precondition");
});

const {allocateParkingSlotIfNeededCore} = require('../src/parking_allocation');
test('bulk retries preserve an existing same-flat vehicle', {skip: !enabled}, async () => {
  const f = await seedFixture();
  await allocateParkingSlotCore({db, auth:f.adminAuth, data:{slotId:f.slotIds[0],flatId:f.flatAId,vehicleId:f.vehicleA1}});
  await assert.rejects(allocateParkingSlotIfNeededCore({db,auth:f.adminAuth,data:{slotId:f.slotIds[0],flatId:f.flatAId,targetTotal:2}}),{code:'already-exists'});
  assert.equal((await db.collection('parkingSlots').doc(f.slotIds[0]).get()).data().vehicleId,f.vehicleA1);
});
test('concurrent bulk allocations stop at target one even when community permits two', {skip: !enabled}, async () => {
  const f=await seedFixture({maxSlotsPerFlat:2});
  const results=await Promise.allSettled(f.slotIds.slice(0,2).map(slotId=>allocateParkingSlotIfNeededCore({db,auth:f.adminAuth,data:{slotId,flatId:f.flatAId,targetTotal:1}})));
  assert.equal(results.filter(r=>r.status==='fulfilled').length,1);
  assert.equal(results.filter(r=>r.status==='rejected').length,1);
});
test('bulk allocation retains P1 authority, limits and strict input', {skip: !enabled}, async () => {
  const f=await seedFixture({maxSlotsPerFlat:1});
  for(const data of [{slotId:f.slotIds[0],flatId:f.flatAId,targetTotal:0},{slotId:f.slotIds[0],flatId:f.flatAId,targetTotal:1,vehicleId:f.vehicleA1}])
    await assert.rejects(allocateParkingSlotIfNeededCore({db,auth:f.adminAuth,data}),{code:'invalid-argument'});
  await assert.rejects(allocateParkingSlotIfNeededCore({db,auth:f.residentAuth,data:{slotId:f.slotIds[0],flatId:f.flatAId,targetTotal:1}}),{code:'permission-denied'});
  await allocateParkingSlotIfNeededCore({db,auth:f.adminAuth,data:{slotId:f.slotIds[0],flatId:f.flatAId,targetTotal:1}});
  await assert.rejects(allocateParkingSlotIfNeededCore({db,auth:f.adminAuth,data:{slotId:f.slotIds[1],flatId:f.flatAId,targetTotal:2}}),{code:'failed-precondition'});
  assert.equal((await db.collection('parkingSlots').doc(f.slotIds[0]).get()).data().vehicleId,null);
});

test('bulk rejects metadata changed after preview', {skip: !enabled}, async () => {
  const f=await seedFixture();
  await assert.rejects(allocateParkingSlotIfNeededCore({db,auth:f.adminAuth,data:{slotId:f.slotIds[0],flatId:f.flatAId,targetTotal:1,slotType:"Two Wheeler",buildingId:f.buildingId}}),{code:'failed-precondition'});
});

test('legacy unitId-only allocation counts without an index', {skip: !enabled}, async () => {
  const f=await seedFixture({maxSlotsPerFlat:1});
  await db.collection('parkingSlots').doc(`legacy-unit-${randomUUID()}`).set({communityId:f.communityId,buildingId:f.buildingId,slotNumber:'Legacy-unit',slotType:'Car',status:'occupied',unitId:f.flatAId});
  await assert.rejects(allocateParkingSlotCore({db,auth:f.adminAuth,data:{slotId:f.slotIds[0],flatId:f.flatAId}}),{code:'failed-precondition'});
});

async function allocateParkingSlotCore(args) {
  const {vehicleId, ...allocation} = args.data;
  const result = await allocateAdminCore({...args, data:allocation});
  if (vehicleId) {
    const flat=(await db.collection('flats').doc(allocation.flatId).get()).data();
    const uid=flat.residentUserId || flat.residentUid;
    const profile=(await db.collection('users').doc(uid).get()).data();
    await setParkingSlotVehicleAssociationCore({db,auth:phoneAuth(uid,profile.phoneNumber),data:{slotId:allocation.slotId,vehicleId}});
  }
  return result;
}

test('Resident exclusively controls association; Admin allocation cannot inject or clear it', {skip: !enabled}, async()=>{
 const f=await seedFixture();const slotId=f.slotIds[0];
 await assert.rejects(allocateAdminCore({db,auth:f.adminAuth,data:{slotId,flatId:f.flatAId,vehicleId:f.vehicleA1}}),{code:'permission-denied'});
 await allocateAdminCore({db,auth:f.adminAuth,data:{slotId,flatId:f.flatAId}});
 for(const auth of [f.adminAuth,phoneAuth('security-user',nextPhone())])await assert.rejects(setParkingSlotVehicleAssociationCore({db,auth,data:{slotId,vehicleId:f.vehicleA1}}),{code:'permission-denied'});
 await setParkingSlotVehicleAssociationCore({db,auth:f.residentAuth,data:{slotId,vehicleId:f.vehicleA1}});
 await assert.rejects(allocateAdminCore({db,auth:f.adminAuth,data:{slotId,flatId:f.flatAId}}),{code:'already-exists'});
 await setParkingSlotVehicleAssociationCore({db,auth:f.residentAuth,data:{slotId,vehicleId:f.vehicleA2}});
 await setParkingSlotVehicleAssociationCore({db,auth:f.residentAuth,data:{slotId,vehicleId:null}});
 assert.equal((await db.collection('parkingSlots').doc(slotId).get()).data().vehicleId,null);
 await setParkingSlotVehicleAssociationCore({db,auth:f.residentAuth,data:{slotId,vehicleId:f.vehicleA1}});
 await unallocateParkingSlotCore({db,auth:f.adminAuth,data:{slotId}});
 assert.equal((await db.collection('parkingVehicleSlotIndex').doc(f.communityId+'__'+f.vehicleA1).get()).exists,false);
});

test('Resident association revalidates flat/community/category and supports household members', {skip: !enabled}, async()=>{
 const f=await seedFixture();const slotId=f.slotIds[0];
 await allocateAdminCore({db,auth:f.adminAuth,data:{slotId,flatId:f.flatAId}});
 const profile=(await db.collection('users').doc(f.residentBUid).get()).data();
 await assert.rejects(setParkingSlotVehicleAssociationCore({db,auth:phoneAuth(f.residentBUid,profile.phoneNumber),data:{slotId,vehicleId:f.vehicleB1}}),{code:'permission-denied'});
 await assert.rejects(setParkingSlotVehicleAssociationCore({db,auth:f.residentAuth,data:{slotId,vehicleId:f.vehicleB1}}),{code:'failed-precondition'});
 const uid='household-'+randomUUID();const a=(await db.collection('users').doc(f.residentAUid).get()).data();
 await db.collection('users').doc(uid).set({...a,uid});
 await setParkingSlotVehicleAssociationCore({db,auth:phoneAuth(uid,a.phoneNumber),data:{slotId,vehicleId:f.vehicleA1}});
 const bike='bike-'+randomUUID();await db.collection('vehicles').doc(bike).set({communityId:f.communityId,flatId:f.flatAId,vehicleType:'Scooter'});
 await assert.rejects(setParkingSlotVehicleAssociationCore({db,auth:f.residentAuth,data:{slotId,vehicleId:bike}}),{code:'failed-precondition'});
 await db.collection('users').doc(uid).update({communityId:'different-community'});
 await assert.rejects(setParkingSlotVehicleAssociationCore({db,auth:phoneAuth(uid,a.phoneNumber),data:{slotId,vehicleId:null}}),{code:'permission-denied'});
});

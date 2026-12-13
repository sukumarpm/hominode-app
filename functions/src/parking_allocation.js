const {requireCommunityCapacity} = require('./subscription_capacity_guard');
const {FieldValue} = require("firebase-admin/firestore");
const {RegistrationError, verifiedPhoneAuth} = require("./register_resident");
const {requireOperationalAdmin, resolveFlatOccupant, operationalAccessFailure} = require("./resident_identity");

const DEFAULT_MAX_SLOTS_PER_FLAT = 2;
const MAX_SLOTS_PER_FLAT_HARD_LIMIT = 20;

const PARKING_SLOTS_COLLECTION = "parkingSlots";
const VEHICLES_COLLECTION = "vehicles";
const FLATS_COLLECTION = "flats";
const USERS_COLLECTION = "users";
const COMMUNITIES_COLLECTION = "communities";
const FLAT_ALLOCATION_INDEX_COLLECTION = "parkingFlatAllocations";
const VEHICLE_ALLOCATION_INDEX_COLLECTION = "parkingVehicleSlotIndex";

function clean(value) {
  return typeof value === "string" ? value.trim() : "";
}

function requireDocId(value, fieldName) {
  const id = clean(value);
  if (!id || id.length > 128 || id.includes("/")) {
    throw new RegistrationError("invalid-argument", `A valid ${fieldName} is required.`);
  }
  return id;
}

function optionalDocId(value, fieldName) {
  if (value == null) return null;
  const id = clean(value);
  if (!id) return null;
  if (id.length > 128 || id.includes("/")) {
    throw new RegistrationError("invalid-argument", `A valid ${fieldName} is required.`);
  }
  return id;
}

function normalizeCategory(value) {
  const normalized = clean(value)
    .toLowerCase()
    .replace(/[_-]+/g, " ")
    .replace(/\s+/g, " ");
  if (!normalized) return null;
  if (normalized === "car") return "Car";
  if (
    normalized === "two wheeler" ||
    normalized === "twowheeler" ||
    normalized === "bike" ||
    normalized === "scooter"
  ) {
    return "Two Wheeler";
  }
  return null;
}

function canonicalSlotCategory(slot) {
  return normalizeCategory(slot?.slotCategory) || normalizeCategory(slot?.slotType);
}

function canonicalVehicleCategory(vehicle) {
  return normalizeCategory(vehicle?.vehicleType) || normalizeCategory(vehicle?.type);
}

function slotIsAssigned(slot) {
  const status = clean(slot?.allocationStatus).toLowerCase();
  if (status === "assigned") return true;
  if (status === "unassigned") return false;
  return clean(slot?.status).toLowerCase() === "occupied";
}

function resolveAssignedFlatId(slot) {
  return clean(slot?.allocatedFlatId) || clean(slot?.flatId) || clean(slot?.unitId) || "";
}

function resolveVehicleOwnerId(vehicle) {
  return clean(vehicle?.userId) || clean(vehicle?.ownerId) || clean(vehicle?.residentId) || clean(vehicle?.uid) || "";
}

function resolveVehicleNumber(vehicle) {
  return clean(vehicle?.vehicleNumber) || clean(vehicle?.plateNumber) || clean(vehicle?.registrationNumber) || "";
}

function resolveFlatLabel(flat, flatId) {
  return clean(flat?.flatLabel) || clean(flat?.unitId) || clean(flat?.flatId) || flatId;
}

function extractMaxSlotsPerFlat(community) {
  const fromSettings = community?.parkingSettings?.maxSlotsPerFlat;
  if (Number.isInteger(fromSettings) && fromSettings > 0) {
    return Math.min(fromSettings, MAX_SLOTS_PER_FLAT_HARD_LIMIT);
  }
  const legacy = community?.maxParkingSlotsPerFlat;
  if (Number.isInteger(legacy) && legacy > 0) {
    return Math.min(legacy, MAX_SLOTS_PER_FLAT_HARD_LIMIT);
  }
  return DEFAULT_MAX_SLOTS_PER_FLAT;
}

function normalizeSlotIdList(value) {
  if (!Array.isArray(value)) return [];
  const unique = [];
  const seen = new Set();
  for (const candidate of value) {
    const id = clean(candidate);
    if (!id || id.length > 128 || id.includes("/") || seen.has(id)) continue;
    seen.add(id);
    unique.push(id);
  }
  return unique;
}

function flatIndexId(communityId, flatId) {
  return `${communityId}__${flatId}`;
}

function vehicleIndexId(communityId, vehicleId) {
  return `${communityId}__${vehicleId}`;
}

function validateCreateParkingSlotInput(data) {
  const allowed = new Set(["slotNumber", "slotType", "buildingId", "notes"]);
  if (
    !data ||
    typeof data !== "object" ||
    Array.isArray(data) ||
    Object.keys(data).some((key) => !allowed.has(key))
  ) {
    throw new RegistrationError("invalid-argument", "A valid parking slot request is required.");
  }
  const slotNumber = clean(data.slotNumber);
  if (!slotNumber || slotNumber.length > 40) {
    throw new RegistrationError("invalid-argument", "A valid slot number is required.");
  }
  const slotCategory = normalizeCategory(data.slotType);
  if (!slotCategory) {
    throw new RegistrationError("invalid-argument", "Parking category must be Car or Two Wheeler.");
  }
  const notes = clean(data.notes).slice(0, 500);
  return {
    slotNumber,
    slotCategory,
    buildingId: requireDocId(data.buildingId, "building ID"),
    notes,
  };
}

function validateAllocateParkingSlotInput(data) {
  const allowed = new Set(["slotId", "flatId", "vehicleId"]);
  if (
    !data ||
    typeof data !== "object" ||
    Array.isArray(data) ||
    Object.keys(data).some((key) => !allowed.has(key))
  ) {
    throw new RegistrationError("invalid-argument", "A valid parking allocation request is required.");
  }
  return {
    slotId: requireDocId(data.slotId, "parking slot"),
    flatId: requireDocId(data.flatId, "flat"),
    vehicleId: optionalDocId(data.vehicleId, "vehicle"),
  };
}

function validateUnallocateParkingSlotInput(data) {
  const allowed = new Set(["slotId"]);
  if (
    !data ||
    typeof data !== "object" ||
    Array.isArray(data) ||
    Object.keys(data).some((key) => !allowed.has(key))
  ) {
    throw new RegistrationError("invalid-argument", "A valid parking unallocation request is required.");
  }
  return {slotId: requireDocId(data.slotId, "parking slot")};
}

function validateSetParkingSlotVehicleInput(data) {
  const allowed = new Set(["slotId", "vehicleId"]);
  if (
    !data ||
    typeof data !== "object" ||
    Array.isArray(data) ||
    Object.keys(data).some((key) => !allowed.has(key))
  ) {
    throw new RegistrationError("invalid-argument", "A valid vehicle association request is required.");
  }
  const slotId = requireDocId(data.slotId, "parking slot");
  return {slotId, vehicleId: optionalDocId(data.vehicleId, "vehicle")};
}

function validateUpdateParkingSlotMetadataInput(data) {
  const allowed = new Set(["slotId", "slotNumber", "slotType", "notes"]);
  if (
    !data ||
    typeof data !== "object" ||
    Array.isArray(data) ||
    Object.keys(data).some((key) => !allowed.has(key))
  ) {
    throw new RegistrationError("invalid-argument", "A valid parking slot metadata update request is required.");
  }
  const slotId = requireDocId(data.slotId, "parking slot");
  const hasSlotNumber = Object.prototype.hasOwnProperty.call(data, "slotNumber");
  const hasSlotType = Object.prototype.hasOwnProperty.call(data, "slotType");
  const hasNotes = Object.prototype.hasOwnProperty.call(data, "notes");
  if (!hasSlotNumber && !hasSlotType && !hasNotes) {
    throw new RegistrationError("invalid-argument", "At least one slot metadata field must be provided.");
  }

  let slotNumber;
  if (hasSlotNumber) {
    slotNumber = clean(data.slotNumber);
    if (!slotNumber || slotNumber.length > 40) {
      throw new RegistrationError("invalid-argument", "A valid slot number is required.");
    }
  }

  let slotCategory;
  if (hasSlotType) {
    slotCategory = normalizeCategory(data.slotType);
    if (!slotCategory) {
      throw new RegistrationError("invalid-argument", "Parking category must be Car or Two Wheeler.");
    }
  }

  const notes = hasNotes ? clean(data.notes).slice(0, 500) : undefined;
  return {
    slotId,
    slotNumber,
    slotCategory,
    notes,
  };
}

function validateDeleteParkingSlotInput(data) {
  const allowed = new Set(["slotId"]);
  if (
    !data ||
    typeof data !== "object" ||
    Array.isArray(data) ||
    Object.keys(data).some((key) => !allowed.has(key))
  ) {
    throw new RegistrationError("invalid-argument", "A valid parking slot deletion request is required.");
  }
  return {slotId: requireDocId(data.slotId, "parking slot")};
}

function normalizeSlotNumber(value) {
  return clean(value).replace(/\s+/g, " ").toLowerCase();
}

async function loadSlotAuthority({db, auth, transaction, slotId}) {
  const slotRef = db.collection(PARKING_SLOTS_COLLECTION).doc(slotId);
  const slotSnapshot = await transaction.get(slotRef);
  if (!slotSnapshot.exists) {
    throw new RegistrationError("not-found", "Parking slot was not found.");
  }
  const slot = slotSnapshot.data();
  const communityId = clean(slot?.communityId);
  if (!communityId) {
    throw new RegistrationError("failed-precondition", "Parking slot community is missing.");
  }
  const actor = await requireOperationalAdmin(db, auth, communityId, transaction);
  return {actor, slotRef, slot, communityId, slotSnapshot};
}

async function loadCommunity({db, transaction, communityId}) {
  const ref = db.collection(COMMUNITIES_COLLECTION).doc(communityId);
  const snapshot = await transaction.get(ref);
  if (!snapshot.exists || snapshot.data()?.isActive !== true) {
    throw new RegistrationError("failed-precondition", "Community is inactive or unavailable.");
  }
  return snapshot.data();
}

async function loadFlatForAllocation({db, transaction, communityId, flatId, slot}) {
  const flatRef = db.collection(FLATS_COLLECTION).doc(flatId);
  const flatSnapshot = await transaction.get(flatRef);
  if (!flatSnapshot.exists) {
    throw new RegistrationError("not-found", "Flat was not found.");
  }
  const flat = flatSnapshot.data();
  if (clean(flat?.communityId) !== communityId) {
    throw new RegistrationError("permission-denied", "Flat is outside the authorized community.");
  }
  if (flat?.isActive === false) {
    throw new RegistrationError("failed-precondition", "Flat is inactive.");
  }
  const flatState = clean(flat?.status).toLowerCase();
  if (["deleted", "removed", "rejected"].includes(flatState)) {
    throw new RegistrationError("failed-precondition", "Flat is unavailable for parking allocation.");
  }
  const slotBuildingId = clean(slot?.buildingId);
  const flatBuildingId = clean(flat?.buildingId);
  if (slotBuildingId && flatBuildingId && slotBuildingId !== flatBuildingId) {
    throw new RegistrationError("failed-precondition", "Parking slot and flat belong to different buildings.");
  }
  return {flat, flatRef, flatSnapshot};
}

function vehicleDirectlyAuthorizesFlat(vehicle, flatId) {
  if (
    [clean(vehicle?.flatId), clean(vehicle?.unitId), clean(vehicle?.assignedFlatId)]
      .filter(Boolean)
      .includes(flatId)
  ) {
    return true;
  }
  const listFields = ["authorizedFlatIds", "authorizedUnitIds", "authorizedFlats"];
  return listFields.some((field) => Array.isArray(vehicle?.[field]) &&
    vehicle[field].some((value) => clean(value) === flatId));
}

async function validateVehicleAssociation({
  db,
  transaction,
  communityId,
  flat,
  flatId,
  slotCategory,
  vehicleId,
}) {
  const vehicleRef = db.collection(VEHICLES_COLLECTION).doc(vehicleId);
  const vehicleSnapshot = await transaction.get(vehicleRef);
  if (!vehicleSnapshot.exists) {
    throw new RegistrationError("not-found", "Vehicle was not found.");
  }
  const vehicle = vehicleSnapshot.data();
  if (clean(vehicle?.communityId) !== communityId) {
    throw new RegistrationError("permission-denied", "Vehicle is outside the authorized community.");
  }
  const vehicleCategory = canonicalVehicleCategory(vehicle);
  if (!vehicleCategory) {
    throw new RegistrationError("failed-precondition", "Vehicle category must be Car or Two Wheeler.");
  }
  if (vehicleCategory !== slotCategory) {
    throw new RegistrationError("failed-precondition", "Vehicle type is incompatible with this parking category.");
  }

  const occupant = resolveFlatOccupant(flat);
  const vehicleOwnerId = resolveVehicleOwnerId(vehicle);
  let ownerProfile = null;
  if (vehicleOwnerId) {
    const ownerSnapshot = await transaction.get(db.collection(USERS_COLLECTION).doc(vehicleOwnerId));
    if (ownerSnapshot.exists) {
      ownerProfile = ownerSnapshot.data();
    }
  }

  const ownerMatchesFlat =
    !!ownerProfile &&
    clean(ownerProfile?.communityId) === communityId &&
    [clean(ownerProfile?.flatId), clean(ownerProfile?.unitId)].includes(flatId);
  const ownerIsOccupant = !!vehicleOwnerId && occupant.uid === vehicleOwnerId;
  const directAssociation = vehicleDirectlyAuthorizesFlat(vehicle, flatId);

  if (!ownerMatchesFlat && !ownerIsOccupant && !directAssociation) {
    throw new RegistrationError(
      "failed-precondition",
      "Vehicle owner is not associated with the selected flat.",
    );
  }

  return {
    vehicleId,
    vehicle,
    vehicleCategory,
    vehicleNumber: resolveVehicleNumber(vehicle),
    vehicleOwnerId,
    ownerProfile,
  };
}

async function loadVehicleSnapshot({db, transaction, communityId, vehicleId}) {
  if (!vehicleId) return null;
  const vehicleSnapshot = await transaction.get(db.collection(VEHICLES_COLLECTION).doc(vehicleId));
  if (!vehicleSnapshot.exists) {
    throw new RegistrationError("failed-precondition", "Assigned vehicle reference is invalid.");
  }
  const vehicle = vehicleSnapshot.data();
  if (clean(vehicle?.communityId) !== communityId) {
    throw new RegistrationError("failed-precondition", "Assigned vehicle is outside the authorized community.");
  }
  return vehicle;
}

async function ensureSlotNumberUniqueness({
  db,
  transaction,
  communityId,
  buildingId,
  slotNumber,
  excludeSlotId = null,
}) {
  const normalizedSlotNumber = normalizeSlotNumber(slotNumber);
  const query = db.collection(PARKING_SLOTS_COLLECTION).where("buildingId", "==", buildingId);
  const querySnapshot = await transaction.get(query);
  for (const doc of querySnapshot.docs) {
    if (excludeSlotId && doc.id === excludeSlotId) continue;
    const slot = doc.data();
    if (clean(slot?.communityId) !== communityId) continue;
    if (normalizeSlotNumber(slot?.slotNumber) !== normalizedSlotNumber) continue;
    throw new RegistrationError(
      "already-exists",
      "Parking slot number already exists in this building.",
    );
  }
}

async function ensureVehicleUniqueness({
  db,
  transaction,
  communityId,
  slotId,
  vehicleId,
}) {
  const indexRef = db.collection(VEHICLE_ALLOCATION_INDEX_COLLECTION).doc(
    vehicleIndexId(communityId, vehicleId),
  );
  const indexSnapshot = await transaction.get(indexRef);
  const indexedSlotId = clean(indexSnapshot.data()?.slotId);

  if (indexedSlotId && indexedSlotId !== slotId) {
    const indexedSlotSnapshot = await transaction.get(
      db.collection(PARKING_SLOTS_COLLECTION).doc(indexedSlotId),
    );
    if (indexedSlotSnapshot.exists) {
      const indexedSlot = indexedSlotSnapshot.data();
      if (
        clean(indexedSlot?.communityId) === communityId &&
        slotIsAssigned(indexedSlot) &&
        clean(indexedSlot?.vehicleId) === vehicleId
      ) {
        throw new RegistrationError(
          "already-exists",
          "Vehicle is already associated with another parking slot.",
        );
      }
    }
  }

  const query = db.collection(PARKING_SLOTS_COLLECTION).where("vehicleId", "==", vehicleId);
  const querySnapshot = await transaction.get(query);
  for (const doc of querySnapshot.docs) {
    if (doc.id === slotId) continue;
    const value = doc.data();
    if (
      clean(value?.communityId) === communityId &&
      slotIsAssigned(value) &&
      clean(value?.vehicleId) === vehicleId
    ) {
      throw new RegistrationError(
        "already-exists",
        "Vehicle is already associated with another parking slot.",
      );
    }
  }

  return {indexRef};
}

async function loadFlatAllocationState({
  db,
  transaction,
  communityId,
  flatId,
}) {
  const indexRef = db.collection(FLAT_ALLOCATION_INDEX_COLLECTION).doc(
    flatIndexId(communityId, flatId),
  );
  const indexSnapshot = await transaction.get(indexRef);
  const indexedIds = normalizeSlotIdList(indexSnapshot.data()?.slotIds);

  const authoritativeIds = new Set();
  for (const query of [
    db.collection(PARKING_SLOTS_COLLECTION).where("allocatedFlatId", "==", flatId),
    db.collection(PARKING_SLOTS_COLLECTION).where("flatId", "==", flatId),
    db.collection(PARKING_SLOTS_COLLECTION).where("unitId", "==", flatId),
  ]) {
    const querySnapshot = await transaction.get(query);
    for (const doc of querySnapshot.docs) {
      const slot = doc.data();
      if (clean(slot?.communityId) !== communityId) continue;
      if (!slotIsAssigned(slot)) continue;
      if (resolveAssignedFlatId(slot) !== flatId) continue;
      authoritativeIds.add(doc.id);
    }
  }

  for (const indexedId of indexedIds) {
    if (authoritativeIds.has(indexedId)) continue;
    const slotSnapshot = await transaction.get(
      db.collection(PARKING_SLOTS_COLLECTION).doc(indexedId),
    );
    if (!slotSnapshot.exists) continue;
    const slot = slotSnapshot.data();
    if (clean(slot?.communityId) !== communityId) continue;
    if (!slotIsAssigned(slot)) continue;
    if (resolveAssignedFlatId(slot) !== flatId) continue;
    authoritativeIds.add(indexedId);
  }

  const mergedIds = normalizeSlotIdList([...authoritativeIds]);
  return {indexRef, slotIds: mergedIds};
}

function buildFlatIndexPayload({communityId, flatId, slotIds, maxSlotsPerFlat, actorUid}) {
  return {
    communityId,
    flatId,
    slotIds,
    slotCount: slotIds.length,
    maxSlotsPerFlat,
    updatedBy: actorUid,
    updatedAt: FieldValue.serverTimestamp(),
  };
}

function residentForSlot({flat, vehicleAssociation, slot}) {
  const occupant = resolveFlatOccupant(flat).uid || null;
  const vehicleOwner = vehicleAssociation?.vehicleOwnerId || null;
  const legacyResident = clean(slot?.residentUserId) || clean(slot?.userId) || null;
  const residentUserId = occupant || vehicleOwner || legacyResident;
  const userId = vehicleOwner || occupant || legacyResident;
  return {residentUserId, userId};
}

function assignedSlotPatch({
  slot,
  flat,
  flatId,
  actorUid,
  vehicleAssociation,
  preserveAssignmentTime = false,
}) {
  const slotCategory = canonicalSlotCategory(slot);
  if (!slotCategory) {
    throw new RegistrationError(
      "failed-precondition",
      "Parking slot category must be Car or Two Wheeler.",
    );
  }
  const resident = residentForSlot({flat, vehicleAssociation, slot});
  const patch = {
    allocationStatus: "assigned",
    status: "occupied",
    slotCategory,
    slotType: slotCategory,
    allocatedFlatId: flatId,
    flatId,
    allocatedBuildingId: clean(flat?.buildingId) || null,
    allocatedUnitLabel: resolveFlatLabel(flat, flatId),
    vehicleId: vehicleAssociation?.vehicleId || null,
    vehicleNumber: vehicleAssociation?.vehicleNumber || null,
    userId: resident.userId,
    residentUserId: resident.residentUserId,
    allocationUpdatedBy: actorUid,
    updatedAt: FieldValue.serverTimestamp(),
    unassignedAt: null,
  };
  if (!preserveAssignmentTime) {
    patch.assignedAt = FieldValue.serverTimestamp();
    patch.assignedBy = actorUid;
  }
  return patch;
}

async function createParkingSlotCore({db, auth, data}) {
  const input = validateCreateParkingSlotInput(data);
  const buildingRef = db.collection("buildings").doc(input.buildingId);

  return db.runTransaction(async (transaction) => {
    const buildingSnapshot = await transaction.get(buildingRef);
    if (!buildingSnapshot.exists) {
      throw new RegistrationError("not-found", "Building was not found.");
    }
    const building = buildingSnapshot.data();
    const communityId = clean(building?.communityId);
    if (!communityId) {
      throw new RegistrationError("failed-precondition", "Building community is missing.");
    }

    const actor = await requireOperationalAdmin(db, auth, communityId, transaction);
    const community = await loadCommunity({db, transaction, communityId});
    const maxSlotsPerFlat = extractMaxSlotsPerFlat(community);
    await ensureSlotNumberUniqueness({
      db,
      transaction,
      communityId,
      buildingId: input.buildingId,
      slotNumber: input.slotNumber,
    });

    await requireCommunityCapacity(db, transaction, communityId, {maxParkingSlots: 1});
    const slotRef = db.collection(PARKING_SLOTS_COLLECTION).doc();
    transaction.create(slotRef, {
      slotNumber: input.slotNumber,
      slotType: input.slotCategory,
      slotCategory: input.slotCategory,
      buildingId: input.buildingId,
      communityId,
      notes: input.notes,
      allocationStatus: "unassigned",
      status: "vacant",
      allocatedFlatId: null,
      allocatedBuildingId: null,
      allocatedUnitLabel: null,
      flatId: null,
      vehicleId: null,
      vehicleNumber: null,
      userId: null,
      residentUserId: null,
      maxSlotsPerFlat,
      createdBy: actor.uid,
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });

    return {
      slotId: slotRef.id,
      slotNumber: input.slotNumber,
      slotType: input.slotCategory,
      buildingId: input.buildingId,
      communityId,
      allocationStatus: "unassigned",
    };
  });
}

async function updateParkingSlotMetadataCore({db, auth, data}) {
  const input = validateUpdateParkingSlotMetadataInput(data);

  return db.runTransaction(async (transaction) => {
    const authority = await loadSlotAuthority({db, auth, transaction, slotId: input.slotId});
    const slot = authority.slot;
    const existingSlotCategory = canonicalSlotCategory(slot);
    if (!existingSlotCategory) {
      throw new RegistrationError("failed-precondition", "Parking slot category must be Car or Two Wheeler.");
    }

    const buildingId = clean(slot?.buildingId);
    if (!buildingId) {
      throw new RegistrationError("failed-precondition", "Parking slot building is missing.");
    }

    const nextSlotNumber = input.slotNumber || clean(slot?.slotNumber);
    if (!nextSlotNumber) {
      throw new RegistrationError("failed-precondition", "Parking slot number is missing.");
    }
    if (nextSlotNumber.length > 40) {
      throw new RegistrationError("invalid-argument", "A valid slot number is required.");
    }

    const currentNormalizedSlotNumber = normalizeSlotNumber(slot?.slotNumber);
    if (normalizeSlotNumber(nextSlotNumber) !== currentNormalizedSlotNumber) {
      await ensureSlotNumberUniqueness({
        db,
        transaction,
        communityId: authority.communityId,
        buildingId,
        slotNumber: nextSlotNumber,
        excludeSlotId: input.slotId,
      });
    }

    const nextSlotCategory = input.slotCategory || existingSlotCategory;
    if (!nextSlotCategory) {
      throw new RegistrationError("failed-precondition", "Parking slot category must be Car or Two Wheeler.");
    }
    if (nextSlotCategory !== existingSlotCategory && slotIsAssigned(slot)) {
      const currentVehicleId = clean(slot?.vehicleId) || null;
      const assignedVehicle = await loadVehicleSnapshot({
        db,
        transaction,
        communityId: authority.communityId,
        vehicleId: currentVehicleId,
      });
      if (assignedVehicle) {
        const vehicleCategory = canonicalVehicleCategory(assignedVehicle);
        if (vehicleCategory !== nextSlotCategory) {
          throw new RegistrationError(
            "failed-precondition",
            "Cannot change parking category while an incompatible vehicle is associated.",
          );
        }
      }
    }

    const patch = {
      updatedAt: FieldValue.serverTimestamp(),
      metadataUpdatedBy: authority.actor.uid,
    };
    if (input.slotNumber) patch.slotNumber = input.slotNumber;
    if (input.slotCategory) {
      patch.slotType = input.slotCategory;
      patch.slotCategory = input.slotCategory;
    }
    if (input.notes !== undefined) patch.notes = input.notes;

    transaction.set(authority.slotRef, patch, {merge: true});

    return {
      slotId: input.slotId,
      slotNumber: input.slotNumber || clean(slot?.slotNumber) || "",
      slotType: input.slotCategory || existingSlotCategory,
      communityId: authority.communityId,
      buildingId,
      allocationStatus: slotIsAssigned(slot) ? "assigned" : "unassigned",
    };
  });
}

async function allocateParkingSlotCore({db, auth, data, targetTotal = null, expectedCategory = null, expectedBuildingId = null}) {
  const input = validateAllocateParkingSlotInput(data);
  if (input.vehicleId) throw new RegistrationError("permission-denied", "Only Residents may associate vehicles.");

  return db.runTransaction(async (transaction) => {
    const authority = await loadSlotAuthority({db, auth, transaction, slotId: input.slotId});
    const slot = authority.slot;
    const slotCategory = canonicalSlotCategory(slot);
    if (!slotCategory) {
      throw new RegistrationError("failed-precondition", "Parking slot category must be Car or Two Wheeler.");
    }
    if ((expectedCategory && slotCategory !== expectedCategory) ||
        (expectedBuildingId && clean(slot.buildingId) !== expectedBuildingId)) {
      throw new RegistrationError("failed-precondition", "Parking slot category or building changed since preview.");
    }
    const assigned = slotIsAssigned(slot);
    const currentlyAssignedFlatId = resolveAssignedFlatId(slot);
    if (targetTotal !== null && (assigned || currentlyAssignedFlatId || clean(slot.vehicleId))) {
      throw new RegistrationError("already-exists", "Bulk allocation requires an unassigned slot with no vehicle.");
    }
    if (assigned) {
      throw new RegistrationError("already-exists", "Parking slot is already assigned to another flat.");
    }

    const {flat} = await loadFlatForAllocation({
      db,
      transaction,
      communityId: authority.communityId,
      flatId: input.flatId,
      slot,
    });

    const community = await loadCommunity({
      db,
      transaction,
      communityId: authority.communityId,
    });
    const maxSlotsPerFlat = extractMaxSlotsPerFlat(community);
    const flatAllocationState = await loadFlatAllocationState({
      db,
      transaction,
      communityId: authority.communityId,
      flatId: input.flatId,
    });
    const slotIds = [...flatAllocationState.slotIds];
    if (targetTotal !== null && slotIds.length >= Math.min(targetTotal, maxSlotsPerFlat)) {
      throw new RegistrationError("failed-precondition", "Flat already meets the requested parking target.");
    }
    if (!slotIds.includes(input.slotId) && slotIds.length >= maxSlotsPerFlat) {
      throw new RegistrationError(
        "failed-precondition",
        `Flat cannot have more than ${maxSlotsPerFlat} parking slot assignments.`,
      );
    }
    if (!slotIds.includes(input.slotId)) {
      slotIds.push(input.slotId);
    }

    let vehicleAssociation = null;
    let vehicleIndexRef = null;
    if (input.vehicleId) {
      vehicleAssociation = await validateVehicleAssociation({
        db,
        transaction,
        communityId: authority.communityId,
        flat,
        flatId: input.flatId,
        slotCategory,
        vehicleId: input.vehicleId,
      });
      ({indexRef: vehicleIndexRef} = await ensureVehicleUniqueness({
        db,
        transaction,
        communityId: authority.communityId,
        slotId: input.slotId,
        vehicleId: input.vehicleId,
      }));
    }

    const previousVehicleId = clean(slot?.vehicleId) || null;
    const preserveAssignmentTime = assigned && currentlyAssignedFlatId === input.flatId;

    transaction.set(
      authority.slotRef,
      assignedSlotPatch({
        slot,
        flat,
        flatId: input.flatId,
        actorUid: authority.actor.uid,
        vehicleAssociation,
        preserveAssignmentTime,
      }),
      {merge: true},
    );

    transaction.set(
      flatAllocationState.indexRef,
      buildFlatIndexPayload({
        communityId: authority.communityId,
        flatId: input.flatId,
        slotIds,
        maxSlotsPerFlat,
        actorUid: authority.actor.uid,
      }),
      {merge: true},
    );

    if (previousVehicleId && previousVehicleId !== input.vehicleId) {
      transaction.delete(
        db.collection(VEHICLE_ALLOCATION_INDEX_COLLECTION)
          .doc(vehicleIndexId(authority.communityId, previousVehicleId)),
      );
    }
    if (input.vehicleId && vehicleIndexRef) {
      transaction.set(vehicleIndexRef, {
        communityId: authority.communityId,
        vehicleId: input.vehicleId,
        slotId: input.slotId,
        flatId: input.flatId,
        updatedBy: authority.actor.uid,
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
    }
    if (!input.vehicleId && previousVehicleId) {
      transaction.delete(
        db.collection(VEHICLE_ALLOCATION_INDEX_COLLECTION)
          .doc(vehicleIndexId(authority.communityId, previousVehicleId)),
      );
    }

    const resident = residentForSlot({flat, vehicleAssociation, slot});
    return {
      slotId: input.slotId,
      slotNumber: clean(slot?.slotNumber) || "",
      communityId: authority.communityId,
      buildingId: clean(slot?.buildingId) || clean(flat?.buildingId) || "",
      allocationStatus: "assigned",
      flatId: input.flatId,
      flatLabel: resolveFlatLabel(flat, input.flatId),
      vehicleId: vehicleAssociation?.vehicleId || null,
      vehicleNumber: vehicleAssociation?.vehicleNumber || null,
      residentUserId: resident.residentUserId,
      userId: resident.userId,
      maxSlotsPerFlat,
      assignedAtPreserved: preserveAssignmentTime,
    };
  });
}

async function unallocateParkingSlotCore({db, auth, data}) {
  const input = validateUnallocateParkingSlotInput(data);

  return db.runTransaction(async (transaction) => {
    const authority = await loadSlotAuthority({db, auth, transaction, slotId: input.slotId});
    const slot = authority.slot;
    const flatId = resolveAssignedFlatId(slot);
    const previousVehicleId = clean(slot?.vehicleId) || null;
    const previousVehicleNumber = clean(slot?.vehicleNumber) || null;
    const previousResidentUserId = clean(slot?.residentUserId) || clean(slot?.userId) || null;
    const wasAssigned = slotIsAssigned(slot);

    if (flatId) {
      const community = await loadCommunity({
        db,
        transaction,
        communityId: authority.communityId,
      });
      const maxSlotsPerFlat = extractMaxSlotsPerFlat(community);
      const flatAllocationState = await loadFlatAllocationState({
        db,
        transaction,
        communityId: authority.communityId,
        flatId,
      });
      const remainingSlotIds = flatAllocationState.slotIds.filter((slotId) => slotId !== input.slotId);
      if (remainingSlotIds.length > 0) {
        transaction.set(
          flatAllocationState.indexRef,
          buildFlatIndexPayload({
            communityId: authority.communityId,
            flatId,
            slotIds: remainingSlotIds,
            maxSlotsPerFlat,
            actorUid: authority.actor.uid,
          }),
          {merge: true},
        );
      } else {
        transaction.delete(flatAllocationState.indexRef);
      }
    }

    if (previousVehicleId) {
      transaction.delete(
        db.collection(VEHICLE_ALLOCATION_INDEX_COLLECTION)
          .doc(vehicleIndexId(authority.communityId, previousVehicleId)),
      );
    }

    transaction.set(
      authority.slotRef,
      {
        allocationStatus: "unassigned",
        status: "vacant",
        allocatedFlatId: null,
        allocatedBuildingId: null,
        allocatedUnitLabel: null,
        flatId: null,
        vehicleId: null,
        vehicleNumber: null,
        userId: null,
        residentUserId: null,
        allocationUpdatedBy: authority.actor.uid,
        unassignedBy: authority.actor.uid,
        unassignedAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      },
      {merge: true},
    );

    return {
      slotId: input.slotId,
      slotNumber: clean(slot?.slotNumber) || "",
      communityId: authority.communityId,
      allocationStatus: "unassigned",
      previousFlatId: flatId || null,
      previousVehicleId,
      previousVehicleNumber,
      previousResidentUserId,
      wasAssigned,
    };
  });
}

async function deleteParkingSlotCore({db, auth, data}) {
  const input = validateDeleteParkingSlotInput(data);

  return db.runTransaction(async (transaction) => {
    const authority = await loadSlotAuthority({db, auth, transaction, slotId: input.slotId});
    const slot = authority.slot;
    if (slotIsAssigned(slot)) {
      throw new RegistrationError(
        "failed-precondition",
        "Parking slot must be unassigned before deletion.",
      );
    }
    const assignedFlatId = resolveAssignedFlatId(slot);
    if (assignedFlatId) {
      throw new RegistrationError(
        "failed-precondition",
        "Parking slot must clear its flat assignment before deletion.",
      );
    }
    const currentVehicleId = clean(slot?.vehicleId) || null;
    if (currentVehicleId) {
      throw new RegistrationError(
        "failed-precondition",
        "Parking slot must clear vehicle association before deletion.",
      );
    }

    transaction.delete(authority.slotRef);

    return {
      slotId: input.slotId,
      slotNumber: clean(slot?.slotNumber) || "",
      communityId: authority.communityId,
      deleted: true,
    };
  });
}

async function setParkingSlotVehicleAssociationCore({db, auth, data}) {
  const input = validateSetParkingSlotVehicleInput(data);

  return db.runTransaction(async (transaction) => {
    const identity = verifiedPhoneAuth(auth);
    const slotRef = db.collection(PARKING_SLOTS_COLLECTION).doc(input.slotId);
    const snapshot = await transaction.get(slotRef);
    if (!snapshot.exists) throw new RegistrationError("not-found", "Parking slot was not found.");
    const slot = snapshot.data();
    const communityId = clean(slot.communityId);
    const flatId = resolveAssignedFlatId(slot);
    const profileSnapshot = await transaction.get(db.collection(USERS_COLLECTION).doc(identity.uid));
    const profile = profileSnapshot.data();
    const community = await loadCommunity({db, transaction, communityId});
    const profileFlat = clean(profile?.flatId) || clean(profile?.unitId);
    if (!profileSnapshot.exists || profile?.uid !== identity.uid || profile?.phoneNumber !== identity.phoneNumber ||
        operationalAccessFailure(profile, {...community, id:communityId}) || profile?.occupancyStatus === "moved_out" ||
        profileFlat !== flatId || !slotIsAssigned(slot)) {
      throw new RegistrationError("permission-denied", "An authorized Resident of the allocated flat is required.");
    }
    const authority = {communityId, slotRef, actor:{uid:identity.uid}};
    const slotCategory = canonicalSlotCategory(slot);
    if (!slotCategory) {
      throw new RegistrationError("failed-precondition", "Parking slot category must be Car or Two Wheeler.");
    }
    const {flat} = await loadFlatForAllocation({
      db,
      transaction,
      communityId: authority.communityId,
      flatId,
      slot,
    });

    if (clean(profile.buildingId) !== clean(flat.buildingId)) {
      throw new RegistrationError("permission-denied", "Resident building does not match the allocated flat.");
    }
    let vehicleAssociation = null;
    let vehicleIndexRef = null;
    if (input.vehicleId) {
      vehicleAssociation = await validateVehicleAssociation({
        db,
        transaction,
        communityId: authority.communityId,
        flat,
        flatId,
        slotCategory,
        vehicleId: input.vehicleId,
      });
      ({indexRef: vehicleIndexRef} = await ensureVehicleUniqueness({
        db,
        transaction,
        communityId: authority.communityId,
        slotId: input.slotId,
        vehicleId: input.vehicleId,
      }));
    }

    const previousVehicleId = clean(slot?.vehicleId) || null;
    if (previousVehicleId && previousVehicleId !== input.vehicleId) {
      transaction.delete(
        db.collection(VEHICLE_ALLOCATION_INDEX_COLLECTION)
          .doc(vehicleIndexId(authority.communityId, previousVehicleId)),
      );
    }
    if (input.vehicleId && vehicleIndexRef) {
      transaction.set(vehicleIndexRef, {
        communityId: authority.communityId,
        vehicleId: input.vehicleId,
        slotId: input.slotId,
        flatId,
        updatedBy: authority.actor.uid,
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
    }

    const resident = residentForSlot({flat, vehicleAssociation, slot});
    transaction.set(
      authority.slotRef,
      {
        slotCategory,
        slotType: slotCategory,
        vehicleId: vehicleAssociation?.vehicleId || null,
        vehicleNumber: vehicleAssociation?.vehicleNumber || null,
        userId: resident.userId,
        residentUserId: resident.residentUserId,
        allocationUpdatedBy: authority.actor.uid,
        updatedAt: FieldValue.serverTimestamp(),
      },
      {merge: true},
    );

    return {
      slotId: input.slotId,
      slotNumber: clean(slot?.slotNumber) || "",
      communityId: authority.communityId,
      flatId,
      vehicleId: vehicleAssociation?.vehicleId || null,
      vehicleNumber: vehicleAssociation?.vehicleNumber || null,
      previousVehicleId,
      residentUserId: resident.residentUserId,
      userId: resident.userId,
    };
  });
}

// Bulk callers cannot overwrite an assignment, even when the flat matches.
// The target is checked inside the same P1 transaction as slot availability.
async function allocateParkingSlotIfNeededCore({db, auth, data}) {
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      Object.keys(data).some(key => !["slotId", "flatId", "targetTotal", "slotType", "buildingId"].includes(key)) ||
      !Number.isInteger(data.targetTotal) || data.targetTotal < 1 || data.targetTotal > MAX_SLOTS_PER_FLAT_HARD_LIMIT) {
    throw new RegistrationError("invalid-argument", "A valid parking target from 1 to 20 is required.");
  }
  const expectedCategory = data.slotType == null ? null : normalizeCategory(data.slotType);
  if (data.slotType != null && !expectedCategory) throw new RegistrationError("invalid-argument", "Invalid parking category.");
  const expectedBuildingId = data.buildingId == null ? null : requireDocId(data.buildingId, "building ID");
  return allocateParkingSlotCore({db, auth, data: {slotId: data.slotId, flatId: data.flatId}, targetTotal: data.targetTotal, expectedCategory, expectedBuildingId});
}

module.exports = {
  allocateParkingSlotIfNeededCore,
  DEFAULT_MAX_SLOTS_PER_FLAT,
  extractMaxSlotsPerFlat,
  normalizeCategory,
  createParkingSlotCore,
  updateParkingSlotMetadataCore,
  deleteParkingSlotCore,
  allocateParkingSlotCore,
  unallocateParkingSlotCore,
  setParkingSlotVehicleAssociationCore,
};

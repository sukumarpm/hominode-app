// Vehicle and parcel mutations are backend-owned. No financial records are touched.
const {createHash} = require('node:crypto');
const {FieldValue} = require('firebase-admin/firestore');
const {RegistrationError, verifiedPhoneAuth} = require('./register_resident');
const {operationalAccessFailure, resolveFlatOccupant} = require('./resident_identity');

// Deployment-owned environment only; no request or Firestore field can activate this gate.
const operationsEnabled = () => process.env.HOMINODE_MANAGED_OPERATIONS_ENABLED === 'true';

const fail = (message, code = 'failed-precondition') => { throw new RegistrationError(code, message); };
const check = (condition, message, code) => { if (!condition) fail(message, code); };
function text(value, max = 160, required = true) {
  check(typeof value === 'string' && value === value.trim() && value.length <= max &&
    !/[\u0000-\u001f\u007f]/.test(value) && (!required || value.length > 0),
  'Invalid text field.', 'invalid-argument');
  return value;
}
function id(value) {
  text(value, 128);
  check(!/[\/]/.test(value) && !['.', '..'].includes(value) && !/^__.*__$/.test(value),
    'Invalid record ID.', 'invalid-argument');
  return value;
}
function keys(value, allowed) {
  check(value && typeof value === 'object' && !Array.isArray(value) &&
    Object.keys(value).every(key => allowed.includes(key)), 'Unexpected fields.', 'invalid-argument');
}
async function authority(db, tx, auth, communityId) {
  const {uid, phoneNumber} = verifiedPhoneAuth(auth);
  const snapshots = await Promise.all(['admins', 'securityStaff', 'users', 'communities']
    .map(name => tx.get(db.collection(name).doc(name === 'communities' ? communityId : uid))));
  const [admin, security, resident, community] = snapshots.map(snapshot => snapshot.data());
  check(community?.isActive === true, 'Community unavailable.', 'permission-denied');
  check(admin?.role !== 'superAdmin', 'Platform accounts cannot manage community operations.', 'permission-denied');
  const canonical = profile => profile?.uid === uid && profile.phoneNumber === phoneNumber;
  if (canonical(admin) && admin.role === 'admin' && admin.isActive === true &&
    Array.isArray(admin.authorizedCommunityIds) && admin.authorizedCommunityIds.includes(communityId))
    return {uid, role: 'admin', community};
  if (canonical(security) && security.role === 'security' && security.isActive === true &&
    security.communityId === communityId) return {uid, role: 'security', community};
  if (canonical(resident) && !operationalAccessFailure(resident, {...community, id: communityId}) &&
    (resident.occupancyStatus == null || resident.occupancyStatus === 'current'))
    return {uid, role: 'resident', community};
  fail('An authorized active community profile is required.', 'permission-denied');
}

async function residentAssignment(db, tx, residentId, communityId, community) {
  const resident = (await tx.get(db.collection('users').doc(id(residentId)))).data();
  check(resident?.uid === residentId && !operationalAccessFailure(resident, {...community, id: communityId}) &&
    (resident.occupancyStatus == null || resident.occupancyStatus === 'current'),
  'Select an approved current resident in this community.');
  const flatId = id(resident.flatId), buildingId = id(resident.buildingId);
  const [flat, building] = await Promise.all([
    tx.get(db.collection('flats').doc(flatId)), tx.get(db.collection('buildings').doc(buildingId)),
  ]);
  check(flat.data()?.communityId === communityId && flat.data()?.buildingId === buildingId &&
    building.data()?.communityId === communityId && flat.data()?.status === 'occupied' &&
    resolveFlatOccupant(flat.data()).uid === residentId, 'Resident unit assignment requires reconciliation.');
  return {residentId, userId: residentId, flatId, buildingId,
    residentName: resident.name || resident.fullName || '',
    flatLabel: resident.flatLabel || flat.data().flatLabel || flat.data().flatNumber || ''};
}

async function getCommunityOperationsContextCore({db, auth, data}) {
  keys(data, ['communityId']);
  const communityId = id(data.communityId);
  return db.runTransaction(async tx => {
    const actor = await authority(db, tx, auth, communityId);
    if (!operationsEnabled()) return {role:actor.role, communityId, operationsEnabled:false, residents:[]};
    const snapshot = actor.role === 'resident'
      ? {docs: [await tx.get(db.collection('users').doc(actor.uid))]}
      : await tx.get(db.collection('users').where('communityId', '==', communityId).limit(1001));
    check(snapshot.docs.length <= 1000, 'Resident directory exceeds the supported limit. Contact support.');
    const residents = snapshot.docs.flatMap(doc => {
      const profile = doc.data();
      if (profile?.uid !== doc.id || operationalAccessFailure(profile, {...actor.community, id: communityId}) ||
        (profile.occupancyStatus != null && profile.occupancyStatus !== 'current') || !profile.flatId || !profile.buildingId) return [];
      return [{id: doc.id, name: profile.name || profile.fullName || '',
        unit: profile.flatLabel || profile.unitReference || profile.flatId}];
    });
    return {role: actor.role, communityId, operationsEnabled:true, residents};
  });
}

async function manageCommunityOperationCore({db, auth, data}) {
  keys(data, ['communityId', 'module', 'action', 'requestId', 'recordId', 'expectedVersion', 'fields']);
  const communityId = id(data.communityId), requestId = id(data.requestId);
  check(['vehicles', 'parcels'].includes(data.module), 'Unknown module.', 'invalid-argument');
  const vehicle = data.module === 'vehicles';
  check((vehicle ? ['create', 'edit', 'deactivate'] : ['create', 'edit', 'collect', 'cancel']).includes(data.action),
    'Unknown action.', 'invalid-argument');
  const create = data.action === 'create';
  if (!create) {
    id(data.recordId);
    check(Number.isSafeInteger(data.expectedVersion) && data.expectedVersion >= 0,
      'Refresh the record before editing.', 'invalid-argument');
  }
  const fields = data.fields || {};
  keys(fields, vehicle ? ['residentId', 'name', 'type', 'plateNumber', 'color', 'reason'] :
    ['residentId', 'courier', 'trackingId', 'notes', 'collectedBy', 'reason']);
  const digest = createHash('sha256').update(JSON.stringify({communityId, module: data.module,
    action: data.action, recordId: data.recordId || null, expectedVersion: data.expectedVersion ?? null,
    fields: Object.fromEntries(Object.entries(fields).sort(([a], [b]) => a.localeCompare(b)))})).digest('hex');
  const receiptRef = db.collection('communityOperationRequests').doc(
    createHash('sha256').update(`${auth?.uid}:${requestId}`).digest('hex'));
  const records = db.collection(data.module);
  const recordRef = create ? records.doc() : records.doc(data.recordId);
  return db.runTransaction(async tx => {
    const actor = await authority(db, tx, auth, communityId);
    check(vehicle ? ['admin', 'resident'].includes(actor.role) : ['admin', 'security'].includes(actor.role),
      'This role cannot change these records.', 'permission-denied');
    check(operationsEnabled(), 'community_operations_disabled: Managed operations are not activated.', 'failed-precondition');
    const receipt = (await tx.get(receiptRef)).data();
    if (receipt) {
      check(receipt.digest === digest && receipt.communityId === communityId, 'Request ID was already used.', 'already-exists');
      return receipt.result;
    }
    const before = create ? null : (await tx.get(recordRef)).data();
    if (!create) {
      check(before?.communityId === communityId, 'Record unavailable in this community.', 'permission-denied');
      check(before.userId == null || before.residentId == null || before.userId === before.residentId,
        'Historical resident references conflict. Reconcile before editing.');
      check((before.version ?? 0) === data.expectedVersion, 'Record changed. Refresh before retrying.', 'aborted');
      if (vehicle && actor.role === 'resident') check(before.userId === actor.uid &&
        (before.residentId == null || before.residentId === actor.uid), 'Only your own vehicles can be changed.', 'permission-denied');
      check(vehicle ? before.status !== 'inactive' : ['pending', 'overdue'].includes(before.status),
        'This record is no longer editable.');
    }
    let change = {};
    if (create || data.action === 'edit') {
      const residentId = create ? id(fields.residentId) : id(before.residentId || before.userId);
      if (!create && fields.residentId != null) check(fields.residentId === residentId, 'Ownership cannot be reassigned.');
      if (vehicle && actor.role === 'resident') check(residentId === actor.uid, 'Select your own resident record.', 'permission-denied');
      const assignment = await residentAssignment(db, tx, residentId, communityId, actor.community);
      if (!create) check(before.flatId == null || before.flatId === assignment.flatId,
        'Historical unit differs from the current assignment. Contact management.');
      change = {...assignment, ...(vehicle ? {
        name: text(fields.name, 100, false), type: text(fields.type, 40),
        plateNumber: text(fields.plateNumber, 40), vehicleNumber: fields.plateNumber,
        vehicleType: fields.type, color: text(fields.color, 60, false),
      } : {courier: text(fields.courier, 100), trackingId: text(fields.trackingId, 120, false),
        notes: text(fields.notes, 1000, false)}),
      ...(create ? {status: vehicle ? 'active' : 'pending'} : {})};
    }
    if (data.action === 'deactivate') {
      text(fields.reason, 500);
      const slots = await tx.get(db.collection('parkingSlots').where('vehicleId', '==', recordRef.id).limit(1));
      check(slots.empty && !before.parkingSlotId && !before.slotId,
        'Release the parking assignment before deactivating this vehicle.');
      change = {status: 'inactive', deactivatedBy: actor.uid, deactivatedAt: FieldValue.serverTimestamp(),
        deactivationReason: fields.reason};
    }
    if (data.action === 'collect') change = {status: 'collected', collectedBy: text(fields.collectedBy, 120),
      collectedAt: FieldValue.serverTimestamp(), collectedByUid: actor.uid};
    if (data.action === 'cancel') change = {status: 'cancelled', cancellationReason: text(fields.reason, 500),
      cancelledAt: FieldValue.serverTimestamp(), cancelledBy: actor.uid};
    const timestamp = FieldValue.serverTimestamp(), version = (before?.version ?? 0) + 1;
    const after = {...(before || {}), ...change, communityId, version, updatedBy: actor.uid, updatedAt: timestamp,
      ...(create ? {createdBy: actor.uid, createdAt: timestamp,
        ...(!vehicle ? {receivedAt: timestamp, receivedBy: actor.uid} : {})} : {})};
    const result = {success: true, recordId: recordRef.id, version, status: after.status};
    if (create) tx.create(recordRef, after); else tx.update(recordRef, after);
    tx.create(db.collection(`${data.module}/${recordRef.id}/history`).doc(), {
      communityId, actorUid: actor.uid, actorRole: actor.role, action: data.action,
      requestId, occurredAt: timestamp, before, after,
    });
    tx.create(receiptRef, {communityId, actorUid: actor.uid, digest, result, createdAt: timestamp});
    return result;
  });
}

module.exports = {getCommunityOperationsContextCore, manageCommunityOperationCore};

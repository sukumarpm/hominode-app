const originalOperationsGate = process.env.HOMINODE_MANAGED_OPERATIONS_ENABLED;
const test = require('node:test');
const assert = require('node:assert/strict');
const {sosStore} = require('./helpers/sos_store');
const {getCommunityOperationsContextCore: context, manageCommunityOperationCore: manage} = require('../src/community_operations');
test.beforeEach(()=>{process.env.HOMINODE_MANAGED_OPERATIONS_ENABLED='true';});
test.after(()=>{if(originalOperationsGate===undefined) delete process.env.HOMINODE_MANAGED_OPERATIONS_ENABLED; else process.env.HOMINODE_MANAGED_OPERATIONS_ENABLED=originalOperationsGate;});
const phoneNumber = '+639170000000';
const auth = uid => ({uid, token:{phone_number:phoneNumber, firebase:{sign_in_provider:'phone'}}});
async function fixture() {
  const db = sosStore();
  const put = (path, value) => db.collection(path.split('/')[0]).doc(path.split('/')[1]).set(value);
  for (const community of ['C','D']) {
    await put(`communities/${community}`, {isActive:true});
    await put(`buildings/${community}`, {communityId:community});
    await put(`flats/${community}`, {communityId:community,buildingId:community,status:'occupied',residentUserId:community+'r'});
    await put(`users/${community}r`, {uid:community+'r',phoneNumber,role:'resident',residentType:'owner',
      communityId:community,isActive:true,approvalStatus:'approved',status:'active',flatId:community,buildingId:community});
  }
  await put('admins/a', {uid:'a',phoneNumber,role:'admin',isActive:true,authorizedCommunityIds:['C']});
  await put('admins/super', {uid:'super',phoneNumber,role:'superAdmin',isActive:true});
  await put('securityStaff/s', {uid:'s',phoneNumber,role:'security',isActive:true,communityId:'C'});
  let sequence=0;
  const run = (module, action, fields, overrides={}, uid='a') => manage({db,auth:auth(uid),data:{
    communityId:'C',module,action,requestId:`request-${++sequence}`,fields,...overrides}});
  return {db,put,run};
}
const vehicle = {residentId:'Cr', name:'Car',type:'Car',plateNumber:'ABC123',color:'Blue'};
const parcel = {residentId:'Cr',courier:'Courier',trackingId:'TRACK-1',notes:''};

test('vehicle create associates resident and unit, edit synchronizes schemas, deactivate preserves history', async () => {
  const f=await fixture();
  const created=await f.run('vehicles','create',vehicle);
  let saved=(await f.db.collection('vehicles').doc(created.recordId).get()).data();
  assert.equal(saved.userId,'Cr'); assert.equal(saved.flatId,'C'); assert.equal(saved.vehicleNumber,'ABC123');
  const edited=await f.run('vehicles','edit',{...vehicle,plateNumber:'NEW123'}, {recordId:created.recordId,expectedVersion:1});
  const result=await f.run('vehicles','deactivate',{reason:'Sold'}, {recordId:created.recordId,expectedVersion:edited.version});
  saved=(await f.db.collection('vehicles').doc(created.recordId).get()).data();
  assert.equal(result.status,'inactive'); assert.equal(saved.vehicleNumber,'NEW123'); assert.equal(saved.userId,'Cr');
  assert.equal([...f.db.values.keys()].filter(path=>path.includes('/history/')).length,3);
});

test('parcel logging, correction and collection persist actor and time; final records cannot be changed', async () => {
  const f=await fixture(); const created=await f.run('parcels','create',parcel,{},'s');
  await f.run('parcels','edit',{...parcel,courier:'Correct courier'}, {recordId:created.recordId,expectedVersion:1});
  await f.run('parcels','collect',{collectedBy:'Resident at desk'}, {recordId:created.recordId,expectedVersion:2},'s');
  const saved=(await f.db.collection('parcels').doc(created.recordId).get()).data();
  assert.equal(saved.collectedByUid,'s'); assert.equal(saved.collectedBy,'Resident at desk'); assert(saved.collectedAt.toMillis()>0);
  assert.equal(saved.courier,'Correct courier');
  await assert.rejects(f.run('parcels','cancel',{reason:'Undo'}, {recordId:created.recordId,expectedVersion:3}),{code:'failed-precondition'});
});

test('cancellation retains records and reason; empty collection recipient and reason are rejected', async () => {
  const f=await fixture(); const created=await f.run('parcels','create',parcel);
  const scope={recordId:created.recordId,expectedVersion:1};
  await assert.rejects(f.run('parcels','collect',{collectedBy:''},scope),{code:'invalid-argument'});
  await assert.rejects(f.run('parcels','cancel',{reason:''},scope),{code:'invalid-argument'});
  await f.run('parcels','cancel',{reason:'Duplicate entry'},scope);
  assert.equal((await f.db.collection('parcels').doc(created.recordId).get()).data().cancellationReason,'Duplicate entry');
});

test('idempotent retry returns same record, conflicting replay and stale edits fail without audit writes',async()=>{
  const f=await fixture(); const request={requestId:'same'};
  const first=await f.run('vehicles','create',vehicle,request);
  const count=f.db.values.size;
  assert.deepEqual(await f.run('vehicles','create',vehicle,request),first); assert.equal(f.db.values.size,count);
  await assert.rejects(f.run('vehicles','create',{...vehicle,color:'Red'},request),{code:'already-exists'});
  await assert.rejects(f.run('vehicles','edit',vehicle,{recordId:first.recordId,expectedVersion:0}),{code:'aborted'});
  assert.equal(f.db.values.size,count);
});

test('active parking references block soft deactivation',async()=>{
  const f=await fixture();const v=await f.run('vehicles','create',vehicle);
  await f.put('parkingSlots/slot',{communityId:'C',vehicleId:v.recordId,userId:'Cr'});
  await assert.rejects(f.run('vehicles','deactivate',{reason:'Sold'},{recordId:v.recordId,expectedVersion:1}),{code:'failed-precondition'});
});

for(const [uid,module,fields] of [['s','vehicles',vehicle],['Cr','parcels',parcel],['super','vehicles',vehicle],['Dr','vehicles',vehicle]]) {
  test(`${uid} cannot mutate ${module} outside its operational role/scope`,async()=>{
    const f=await fixture(); const before=new Map(f.db.values);
    await assert.rejects(f.run(module,'create',fields,{},uid),{code:'permission-denied'});
    assert.deepEqual(f.db.values,before);
  });
}

test('residents manage only their own vehicles and cannot forge identity fields',async()=>{
  const f=await fixture(); const result=await f.run('vehicles','create',vehicle,{},'Cr');
  await assert.rejects(f.run('vehicles','edit',{...vehicle,residentId:'Dr'}, {recordId:result.recordId,expectedVersion:1},'Cr'));
  await assert.rejects(f.run('vehicles','create',{...vehicle,residentId:'a'}));
  await assert.rejects(f.run('vehicles','create',{...vehicle,residentId:'Dr'}));
  await assert.rejects(f.run('vehicles','create',{...vehicle,communityId:'D'}),{code:'invalid-argument'});
});

test('cross community IDs, inactive and mismatched phone profiles, unauthenticated requests are denied',async()=>{
  const f=await fixture();
  for(const caller of [null,auth('unknown'),{...auth('a'),token:{...auth('a').token,phone_number:'+639170000001'}}])
    await assert.rejects(manage({db:f.db,auth:caller,data:{communityId:'C',module:'vehicles',action:'create',requestId:'bad',fields:vehicle}}));
  await assert.rejects(f.run('vehicles','create',vehicle,{communityId:'D'}),{code:'permission-denied'});
  await f.put('communities/C',{isActive:false});
  await assert.rejects(f.run('vehicles','create',vehicle),{code:'permission-denied'});
});

test('context is scoped and does not leak phone numbers; resident directory is self only',async()=>{
  const f=await fixture();
  for(const uid of ['a','s','Cr']) {
    const result=await context({db:f.db,auth:auth(uid),data:{communityId:'C'}});
    assert.equal(result.residents.length,1); assert.equal(result.residents[0].id,'Cr');
    assert.equal(result.residents[0].phoneNumber,undefined);
  }
});

test('legacy vehicle edit adds canonical aliases without dropping historical fields',async()=>{
  const f=await fixture();await f.put('vehicles/old',{communityId:'C',userId:'Cr',vehicleNumber:'OLD',photoUrl:'evidence',registrationDate:'historical'});
  await f.run('vehicles','edit',vehicle,{recordId:'old',expectedVersion:0});
  const saved=(await f.db.collection('vehicles').doc('old').get()).data();
  assert.equal(saved.photoUrl,'evidence'); assert.equal(saved.registrationDate,'historical'); assert.equal(saved.residentId,'Cr');
});

test('conflicting historical owners cannot be silently reassigned; edits cannot cross communities',async()=>{
  const f=await fixture();await f.put('vehicles/conflict',{communityId:'C',userId:'Dr',residentId:'Cr'});
  await assert.rejects(f.run('vehicles','edit',vehicle,{recordId:'conflict',expectedVersion:0}),{code:'failed-precondition'});
  await f.put('vehicles/foreign',{communityId:'D',userId:'Dr'});
  await assert.rejects(f.run('vehicles','edit',vehicle,{recordId:'foreign',expectedVersion:0}),{code:'permission-denied'});
});

test('inactive staff, moved-out residents and unresolved unit assignment cannot operate',async()=>{
  const f=await fixture();await f.put('securityStaff/s',{uid:'s',phoneNumber,role:'security',isActive:false,communityId:'C'});
  await assert.rejects(f.run('parcels','create',parcel,{},'s'),{code:'permission-denied'});
  await f.put('flats/C',{communityId:'C',buildingId:'C',status:'vacant'});
  await assert.rejects(f.run('vehicles','create',vehicle),{code:'failed-precondition'});
});

test('both operational callables use the existing App Check wrapper',()=>{
  const source=require('node:fs').readFileSync(require.resolve('../src/index'),'utf8');
  for(const name of ['getCommunityOperationsContext','manageCommunityOperation'])
    assert.match(source,new RegExp(`exports\\.${name} = appCheckedCallable\\(${name}Core`));
});

test('default OFF blocks every mutation and idempotent retry without writes; clients cannot activate it',async()=>{
  const f=await fixture();const made=await f.run('vehicles','create',vehicle,{requestId:'retry'});
  delete process.env.HOMINODE_MANAGED_OPERATIONS_ENABLED;
  const before=new Map(f.db.values);
  for(const [module,action,fields] of [['vehicles','create',vehicle],['vehicles','edit',vehicle],['vehicles','deactivate',{reason:'Sold'}],['parcels','create',parcel],['parcels','edit',parcel],['parcels','collect',{collectedBy:'Resident'}],['parcels','cancel',{reason:'Duplicate'}]]) {
    await assert.rejects(f.run(module,action,fields,{recordId:made.recordId,expectedVersion:1}), e=>e.code==='failed-precondition'&&e.message.includes('community_operations_disabled'));
  }
  await assert.rejects(f.run('vehicles','create',vehicle,{requestId:'retry'}),{code:'failed-precondition'});
  await assert.rejects(f.run('vehicles','create',vehicle,{operationsEnabled:true}),{code:'invalid-argument'});
  const result=await context({db:f.db,auth:auth('a'),data:{communityId:'C'}});
  assert.equal(result.operationsEnabled,false);assert.deepEqual(result.residents,[]);
  assert.deepEqual(f.db.values,before);
});

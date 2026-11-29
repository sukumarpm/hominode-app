const originalOperationsGate = process.env.HOMINODE_MANAGED_OPERATIONS_ENABLED;
const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const {initializeTestEnvironment,assertFails,assertSucceeds}=require('@firebase/rules-unit-testing');
const {initializeApp,deleteApp}=require('firebase-admin/app');
const {getFirestore}=require('firebase-admin/firestore');
const {manageCommunityOperationCore:manage}=require('../src/community_operations');
test.beforeEach(()=>{process.env.HOMINODE_MANAGED_OPERATIONS_ENABLED='true';});
test.after(()=>{if(originalOperationsGate===undefined) delete process.env.HOMINODE_MANAGED_OPERATIONS_ENABLED; else process.env.HOMINODE_MANAGED_OPERATIONS_ENABLED=originalOperationsGate;});
const enabled=Boolean(process.env.FIRESTORE_EMULATOR_HOST),phone='+639170000000';
let env,app,db;
const auth=uid=>({uid,token:{phone_number:phone,firebase:{sign_in_provider:'phone'}}});
const client=uid=>env.authenticatedContext(uid,auth(uid).token).firestore();
test.before(async()=>{
  if(!enabled)return;
  const projectId='demo-hominode-operations';
  env=await initializeTestEnvironment({projectId,firestore:{rules:fs.readFileSync(require('node:path').join(__dirname,'../../firestore.rules'),'utf8')}});
  app=initializeApp({projectId},'community-operations-test'); db=getFirestore(app);
  for(const C of ['C','D']) {
    await db.doc(`communities/${C}`).set({isActive:true});
    await db.doc(`buildings/${C}`).set({communityId:C});
    await db.doc(`flats/${C}`).set({communityId:C,buildingId:C,status:'occupied',residentUserId:C+'r'});
    await db.doc(`users/${C}r`).set({uid:C+'r',phoneNumber:phone,communityId:C,buildingId:C,flatId:C,role:'resident',residentType:'owner',approvalStatus:'approved',isActive:true});
  }
  await db.doc('admins/a').set({uid:'a',phoneNumber:phone,role:'admin',isActive:true,authorizedCommunityIds:['C']});
  await db.doc('admins/super').set({uid:'super',phoneNumber:phone,role:'superAdmin',isActive:true});
  await db.doc('securityStaff/s').set({uid:'s',phoneNumber:phone,role:'security',isActive:true,communityId:'C'});
  await db.doc('vehicles/vehicle').set({communityId:'C',userId:'Cr',residentId:'Cr',status:'active'});
  await db.doc('parcels/parcel').set({communityId:'C',residentId:'Cr',userId:'Cr',status:'pending'});
});
test.after(async()=>{if(env)await env.cleanup();if(app)await deleteApp(app);});
const integration=(name,fn)=>test(name,{skip:!enabled},fn);
integration('rules permit assigned Admin/Security and own resident reads; deny foreign and Super Admin',async()=>{
  for(const module of ['vehicles','parcels']) {
    const record=module==='vehicles'?'vehicle':'parcel';
    for(const uid of ['a','s','Cr']) await assertSucceeds(client(uid).doc(`${module}/${record}`).get());
    for(const uid of ['Dr','super']) await assertFails(client(uid).doc(`${module}/${record}`).get());
    await assertFails(env.unauthenticatedContext().firestore().doc(`${module}/${record}`).get());
  }
});
integration('rules deny all direct CRUD and forged audit history even for assigned Admin',async()=>{
  for(const module of ['vehicles','parcels']) for(const uid of ['a','s','Cr']) {
    const record=module==='vehicles'?'vehicle':'parcel', ref=client(uid).doc(`${module}/${record}`);
    await assertFails(ref.update({communityId:'D',status:'collected'}));
    await assertFails(ref.delete());
    await assertFails(client(uid).doc(`${module}/forged`).set({communityId:'C',userId:uid,residentId:uid}));
    await assertFails(client(uid).doc(`${module}/${record}/history/forged`).set({communityId:'C'}));
  }
});
integration('real Firestore transactions persist once on concurrent retries and protect community scope',async()=>{
  const data={communityId:'C',module:'parcels',action:'create',requestId:'emulator-retry',fields:{residentId:'Cr',courier:'Courier',trackingId:'',notes:''}};
  const [a,b]=await Promise.all([manage({db,auth:auth('s'),data}),manage({db,auth:auth('s'),data})]);
  assert.equal(a.recordId,b.recordId);
  assert.equal((await db.collection(`parcels/${a.recordId}/history`).get()).size,1);
  await assert.rejects(manage({db,auth:auth('s'),data:{...data,communityId:'D',requestId:'cross'}}),{code:'permission-denied'});
  await manage({db,auth:auth('a'),data:{communityId:'C',module:'parcels',action:'collect',requestId:'collect',recordId:a.recordId,expectedVersion:1,fields:{collectedBy:'Resident'}}});
  const saved=(await db.doc(`parcels/${a.recordId}`).get()).data();
  assert.equal(saved.collectedByUid,'a');assert(saved.collectedAt.toMillis()>0);
  await assert.rejects(manage({db,auth:auth('Cr'),data:{...data,requestId:'resident-forgery'}}),{code:'permission-denied'});
});
integration('parking rules reject assignments to inactive or foreign vehicles',async()=>{
  await db.doc('vehicles/inactive').set({communityId:'C',userId:'Cr',status:'inactive'});
  await db.doc('vehicles/foreign').set({communityId:'D',userId:'Dr',status:'active'});
  for(const vehicleId of ['inactive','foreign']) await assertFails(client('a').doc('parkingSlots/slot').set({communityId:'C',vehicleId,userId:'Cr'}));
  await assertSucceeds(client('a').doc('parkingSlots/slot').set({communityId:'C',vehicleId:'vehicle',userId:'Cr'}));
});
integration('disabled deployment gate denies authenticated mutations without database changes',async()=>{
  delete process.env.HOMINODE_MANAGED_OPERATIONS_ENABLED;
  const data={communityId:'C',module:'vehicles',action:'create',requestId:'disabled',fields:{residentId:'Cr',name:'Car',type:'Car',plateNumber:'ABC',color:''}};
  const before=(await db.collection('vehicles').get()).size;
  await assert.rejects(manage({db,auth:auth('a'),data}),e=>e.code==='failed-precondition'&&e.message.includes('community_operations_disabled'));
  assert.equal((await db.collection('vehicles').get()).size,before);
});
integration('legacy Resident vehicle CRUD remains authorized by the pre-cutover rules',async()=>{
  const rules=require('node:child_process').execFileSync('git',['show','312a0d0:firestore.rules'],{cwd:require('node:path').resolve(__dirname,'../..'),encoding:'utf8'});
  const legacy=await initializeTestEnvironment({projectId:'demo-hominode-legacy-operations-compat',firestore:{rules}});
  try {
    await legacy.withSecurityRulesDisabled(async c=>{
      await c.firestore().doc('communities/C').set({isActive:true});
      await c.firestore().doc('users/Cr').set({uid:'Cr',phoneNumber:phone,communityId:'C',role:'resident',residentType:'owner',approvalStatus:'approved',isActive:true});
    });
    const own=legacy.authenticatedContext('Cr',auth('Cr').token).firestore();
    const ref=own.doc('vehicles/legacy');
    await assertSucceeds(ref.set({communityId:'C',userId:'Cr',name:'Car',type:'Car',plateNumber:'ABC',color:'Blue'}));
    await assertSucceeds(ref.update({color:'Red'}));
    const foreign=legacy.authenticatedContext('Dr',auth('Dr').token).firestore();
    await assertFails(foreign.doc('vehicles/legacy').update({color:'Other'}));
    await assertSucceeds(ref.delete());
  } finally {await legacy.cleanup();}
});

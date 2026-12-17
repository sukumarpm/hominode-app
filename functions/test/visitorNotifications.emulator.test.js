const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const {initializeApp,deleteApp}=require('firebase-admin/app');
const {getFirestore}=require('firebase-admin/firestore');
const {initializeTestEnvironment,assertSucceeds,assertFails}=require('@firebase/rules-unit-testing');
const {fixture,registerCases,auth}=require('./helpers/visitor_notification_cases');
const enabled=Boolean(process.env.FIRESTORE_EMULATOR_HOST);
let app,db,env;
test.before(async()=>{
  if(!enabled)return;
  const projectId='demo-hominode-visitor-notifications';
  app=initializeApp({projectId},'visitor-notifications');db=getFirestore(app);
  env=await initializeTestEnvironment({projectId,firestore:{host:'127.0.0.1',port:Number(process.env.FIRESTORE_EMULATOR_HOST.split(':').pop()),rules:fs.readFileSync(`${__dirname}/../../firestore.rules`,'utf8')}});
});
test.after(async()=>{if(env)await env.cleanup();if(app)await deleteApp(app);});
async function makeDb(){
  for(const name of ['notifications','visitorNotificationDeliveries','notificationDevices','visitors','visitorHostCredentials','visitorGateCredentialIndex','auditLogs','users','admins','communities','flats'])await db.recursiveDelete(db.collection(name));
  return db;
}
const check=(name,run)=>test(name,{skip:!enabled},run);
registerCases(check,makeDb);
const client=uid=>env.authenticatedContext(uid,auth(uid).token).firestore();
const inbox=(uid,role,communityId='A')=>client(uid).collection('notifications')
  .where('communityId','==',communityId).where('recipientId','==',uid)
  .where('audience','==',role).where('role','==',role).where('appId','==',role);
check('exact Web/mobile inbox queries show request, approval and rejection with recipient-only read state',async()=>{
  const f=await fixture(await makeDb()),issued=await f.invite();await f.dispatch(issued.event);
  for(const uid of ['admin-a','admin-b']){
    const web=await assertSucceeds(inbox(uid,'admin').get());assert.equal(web.size,1);
    const mobile=await assertSucceeds(inbox(uid,'admin').orderBy('createdAt','desc').get());assert.equal(mobile.size,1);
    assert.equal(mobile.docs[0].data().eventType,'visitor_approval_requested');
    await assertSucceeds(mobile.docs[0].ref.update({isRead:true}));
    assert.equal((await assertSucceeds(inbox(uid,'admin').where('isRead','==',false).get())).size,0);
  }
  assert.equal((await assertSucceeds(inbox('host','resident').get())).size,0);
  await f.dispatch(await f.decide(issued.visitorId));
  const rejected=await f.invite();await f.dispatch(await f.decide(rejected.visitorId,'reject'));
  const resident=await assertSucceeds(inbox('host','resident').get());
  assert.deepEqual(resident.docs.map(d=>d.data().eventType).sort(),['visitor_approved','visitor_rejected']);
  for(const doc of resident.docs)await assertSucceeds(doc.ref.update({isRead:true}));
  const request=(await f.notifications()).find(d=>d.data().recipientId==='admin-a');
  for(const uid of ['host','admin-b','foreign','inactive','platform']){
    await assertFails(client(uid).collection('notifications').doc(request.id).get());
    await assertFails(client(uid).collection('notifications').doc(request.id).update({isRead:true}));
  }
  for(const uid of ['admin-a','admin-b','foreign','platform'])await assertFails(client(uid).collection('notifications').doc(resident.docs[0].id).get());
  await assertFails(inbox('platform','admin').get());await assertFails(inbox('foreign','admin').get());
  await assertFails(client('host').collection('notifications').doc('forged').set(resident.docs[0].data()));
  await assertFails(client('admin-a').collection('visitorNotificationDeliveries').get());
});

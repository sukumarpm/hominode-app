const assert = require('node:assert/strict');
const {createVisitorInvitationCore,getVisitorCredentialsCore} = require('../../src/visitor_credentials');
const {decideVisitorInvitationCore} = require('../../src/visitor_policy_management');
const {dispatchVisitorDecisionCore} = require('../../src/visitor_notifications');
const {notificationAudienceKey} = require('../../src/notifications');
const phone = '+639170000000';
const auth = uid => ({uid,token:{phone_number:phone,firebase:{sign_in_provider:'phone'}}});
const hmacKey = 'synthetic-visitor-notifications-test-hmac-key';
async function fixture(db, {required=true}={}) {
  for(const communityId of ['A','B']) await db.collection('communities').doc(communityId).set({isActive:true,timeZone:'Asia/Manila',visitorPolicyRolloutReady:true,
    visitorPolicy:{schemaVersion:1,revision:1,enabled:true,timeZone:'Asia/Manila',approvalMode:required?'all_approval_required':'resident_authorized',emergency:null,pets:{mode:'allowed',normalMode:'allowed',restriction:null}}});
  const resident={uid:'host',phoneNumber:phone,role:'resident',approvalStatus:'approved',isActive:true,status:'active',communityId:'A',flatId:'flat',residentType:'owner',ownershipType:'owner',identityVerificationStatus:'not_required',name:'Resident'};
  await db.collection('users').doc('host').set(resident);
  await db.collection('flats').doc('flat').set({communityId:'A',status:'occupied',residentUserId:'host',flatLabel:'N014'});
  for(const [uid,patch] of [['admin-a',{}],['admin-b',{}],['foreign',{authorizedCommunityIds:['B']}],['inactive',{isActive:false}],['platform',{role:'superAdmin'}],['alias',{uid:'different-canonical-uid'}]]) {
    await db.collection('admins').doc(uid).set({uid,phoneNumber:phone,role:'admin',isActive:true,authorizedCommunityIds:['A'],...patch});
  }
  for(const [uid,role] of [['host','resident'],['admin-a','admin']]) await db.collection('notificationDevices').doc(uid).set({uid,role,appId:role,communityId:'A',active:true,token:`token-${uid}`,audienceKey:notificationAudienceKey({uid,role,appId:role,communityId:'A'})});
  // Matching lookup keys never excuse mismatched canonical device fields.
  for(const [field,value] of [['uid','foreign'],['role','admin'],['appId','admin'],['communityId','B'],['active',false]]) await db.collection('notificationDevices').doc(`bad-${field}`).set({uid:'host',role:'resident',appId:'resident',communityId:'A',active:true,token:`bad-${field}`,audienceKey:notificationAudienceKey({uid:'host',role:'resident',appId:'resident',communityId:'A'}),[field]:value});
  const pushes=[];
  const messaging={sendEachForMulticast:async message=>{pushes.push(message);return {successCount:message.tokens.length,failureCount:0,responses:message.tokens.map(()=>({success:true}))};}};
  const dispatch = (event,extra={}) => dispatchVisitorDecisionCore({db,messaging,event,waitForRetry:async()=>{},...extra});
  const invite = async () => {
    const result=await createVisitorInvitationCore({db,auth:auth('host'),hmacKey,data:{visitorName:'Guest',purpose:'Visit',expectedArrival:Date.now()+3600000}});
    const snapshot=await db.collection('visitors').doc(result.visitorId).get();
    return {...result,snapshot,event:{id:'created',params:{visitorId:result.visitorId},data:snapshot}};
  };
  const decide = async (visitorId,action='approve') => {
    const ref=db.collection('visitors').doc(visitorId),value=(await ref.get()).data(),before={data:()=>value};
    await decideVisitorInvitationCore({db,auth:auth('admin-a'),data:{communityId:'A',visitorId,action,expectedRevision:before.data().authorizationRevision,reason:'Community decision'}});
    return {id:'decided',params:{visitorId},data:{before,after:await ref.get()}};
  };
  const notifications=async()=> (await db.collection('notifications').get()).docs;
  return {db,dispatch,invite,decide,notifications,pushes};
}
function registerCases(test,makeDb) {
  test('pending invitation notifies multiple canonical Community Admins, including one with no push device',async()=>{
    const f=await fixture(await makeDb()),issued=await f.invite();
    assert.equal(issued.credentialsAvailable,false);
    const result=await f.dispatch(issued.event);
    assert.equal(result.recipients,2);
    const notices=await f.notifications();assert.equal(notices.length,2);
    assert.deepEqual(notices.map(n=>n.data().recipientId).sort(),['admin-a','admin-b']);
    for(const doc of notices) {
      const n=doc.data();
      assert.equal(n.eventType,'visitor_approval_requested');assert.equal(n.type,'visitor');
      assert.equal(n.communityId,'A');assert.equal(n.appId,'admin');assert.equal(n.role,'admin');assert.equal(n.audience,'admin');assert.equal(n.isRead,false);
      assert(!JSON.stringify(n).includes('qrToken'));assert(!JSON.stringify(n).includes('manualCode'));
    }
    assert.deepEqual(f.pushes.flatMap(p=>p.tokens),['token-admin-a']);
    assert.equal(result.deliveries.filter(d=>d.deliveryStatus==='no_devices').length,1);
    for(const p of f.pushes) assert.deepEqual(Object.keys(p.data).sort(),['communityId','entityId','eventType','type']);
  });
  test('auto-authorized and disabled-policy invitations do not send approval requests',async()=>{
    const f=await fixture(await makeDb(),{required:false});
    const issued=await f.invite();assert(issued.qrToken);assert.equal((await f.dispatch(issued.event)).ignored,true);
    await f.db.collection('communities').doc('A').update({visitorPolicy:{...(await f.db.collection('communities').doc('A').get()).data().visitorPolicy,enabled:false,schemaVersion:1,revision:2,timeZone:'Asia/Manila',approvalMode:'all_approval_required',pets:{mode:'allowed',normalMode:'allowed',restriction:null}}});
    const disabled=await f.invite();assert.equal((await f.dispatch(disabled.event)).ignored,true);
    assert.equal((await f.notifications()).length,0);
  });
  test('current approval and rejection callables produce compatible private Resident inbox records',async()=>{
    const f=await fixture(await makeDb());
    for(const action of ['approve','reject']) {
      const issued=await f.invite(),event=await f.decide(issued.visitorId,action);
      const result=await f.dispatch(event);assert.equal(result.deliveryStatus,'sent');
      const notice=(await f.notifications()).find(n=>n.data().sourceEntityId===issued.visitorId).data();
      assert.equal(notice.eventType,action==='approve'?'visitor_approved':'visitor_rejected');
      for(const field of ['appId','role','audience'])assert.equal(notice[field],'resident');
      assert.equal(notice.recipientId,'host');assert.equal(notice.isRead,false);assert.equal(notice.deliveryStatus,'sent');
      assert(!JSON.stringify(notice).includes('Community decision')); // No internal decision reason or credential data.
      if(action==='approve') assert((await getVisitorCredentialsCore({db:f.db,auth:auth('host'),data:{visitorId:issued.visitorId},hmacKey})).qrToken);
    }
    assert.deepEqual(f.pushes.flatMap(p=>p.tokens),['token-host','token-host']);
  });
  test('duplicate and concurrent creation/decision deliveries create one inbox per recipient and do not resend',async()=>{
    const f=await fixture(await makeDb()),issued=await f.invite();
    await Promise.all(Array.from({length:4},(_,i)=>f.dispatch({...issued.event,id:`creation-${i}`})));
    assert.equal((await f.notifications()).length,2);assert.equal(f.pushes.length,1);
    const decided=await f.decide(issued.visitorId);
    await Promise.all(Array.from({length:4},(_,i)=>f.dispatch({...decided,id:`decision-${i}`})));
    assert.equal((await f.notifications()).length,3);assert.equal(f.pushes.length,2);
    assert.equal((await f.db.collection('visitorNotificationDeliveries').get()).docs.length,3);
  });
  test('push failures retain Admin and Resident inboxes and cannot undo invitation, approval or credentials',async()=>{
    const f=await fixture(await makeDb()),issued=await f.invite();
    const outage={messaging:{sendEachForMulticast:async()=>{throw Error('Synthetic FCM outage');}}};
    const request=await f.dispatch(issued.event,outage);assert.equal(request.deliveries.filter(d=>d.deliveryStatus==='failed').length,1);
    assert.equal((await f.notifications()).length,2);
    const decided=await f.decide(issued.visitorId);assert.equal((await f.dispatch(decided,outage)).deliveryStatus,'failed');
    assert.equal((await f.notifications()).length,3);
    assert.equal((await f.db.collection('visitors').doc(issued.visitorId).get()).data().status,'approved');
    assert((await getVisitorCredentialsCore({db:f.db,auth:auth('host'),data:{visitorId:issued.visitorId},hmacKey})).qrToken);
    assert.equal((await f.dispatch(decided)).duplicate,true);
  });
  test('a moved/inactive host or inconsistent invitation scope never leaks to another community',async()=>{
    const f=await fixture(await makeDb()),issued=await f.invite();
    await f.db.collection('users').doc('host').update({communityId:'B'});
    assert.equal((await f.dispatch(issued.event)).recipientUnavailable,true);
    await f.db.collection('users').doc('host').update({communityId:'A',isActive:false});
    assert.equal((await f.dispatch(issued.event)).recipientUnavailable,true);
    const after={...issued.snapshot.data(),residentId:'different-host'};
    assert.equal((await f.dispatch({...issued.event,data:{data:()=>after}})).ignored,true);
    assert.equal((await f.notifications()).length,0);assert.equal(f.pushes.length,0);
  });
}
module.exports={fixture,registerCases,auth};

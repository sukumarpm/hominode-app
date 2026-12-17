const test=require('node:test');
const {sosStore}=require('./helpers/sos_store');
require('./helpers/visitor_notification_cases').registerCases(test,async()=>sosStore());

const assert=require('node:assert/strict');
const fs=require('node:fs');
const {fixture}=require('./helpers/visitor_notification_cases');
const {eventForTransition}=require('../src/visitor_notifications');
test('creation trigger reuses the dispatcher and existing decision trigger remains registered',()=>{
  const source=fs.readFileSync(require.resolve('../src/index'),'utf8');
  assert.match(source,/exports\.dispatchVisitorApprovalRequestNotification = onDocumentCreated\(\{[\s\S]*?document: "visitors\/\{visitorId\}"[\s\S]*?retry: true[\s\S]*?dispatchVisitorDecisionCore/);
  assert.match(source,/exports\.dispatchVisitorDecisionNotification = onDocumentUpdated/);
});
test('a retried transaction that loses the claim never sends the discarded attempt push',async()=>{
  const db=sosStore(),f=await fixture(db),issued=await f.invite(),event=await f.decide(issued.visitorId);
  db.runTransaction=async work=>{
    await work({get:async()=>({exists:false}),create:()=>{}});
    return work({get:async()=>({exists:true}),create:()=>assert.fail('duplicate write')});
  };
  assert.equal((await f.dispatch(event)).duplicate,true);assert.equal(f.pushes.length,0);
});
test('ordinary updates, legacy/unmanaged pending records and policy-free pending flags do not request approval',()=>{
  const pending={authorizationManaged:true,authorizationState:'pending_admin',status:'expected',isApproved:false,createdAt:new Date(),hostUserId:'host'};
  assert.equal(eventForTransition({},pending),null);
  const policy={enforced:true,approvalMode:'tenant_approval_required',residentType:'owner'};
  assert.equal(eventForTransition({},{...pending,visitorPolicySnapshot:policy}),null);
  assert.equal(eventForTransition({status:'expected'},{...pending,visitorPolicySnapshot:{...policy,approvalMode:'all_approval_required'}}),null);
  assert.equal(eventForTransition({},{...pending,visitorPolicySnapshot:{...policy,residentType:'tenant'}}).eventType,'visitor_approval_requested');
});
test('credential-shaped values embedded in a visitor name are redacted from inbox and push copy',async()=>{
  const f=await fixture(sosStore()),issued=await f.invite();
  const secret=(await f.db.collection('visitorHostCredentials').doc(issued.visitorId).get()).data();
  await f.dispatch({...issued.event,data:{data:()=>({...issued.snapshot.data(),visitorName:`Guest ${secret.qrToken} ${secret.manualCode}`})}});
  const serialized=JSON.stringify({inbox:(await f.notifications()).map(doc=>doc.data()),pushes:f.pushes});
  assert(!serialized.includes(secret.qrToken));assert(!serialized.includes(secret.manualCode));
});

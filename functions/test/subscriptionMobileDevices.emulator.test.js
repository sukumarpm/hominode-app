const test = require("node:test");
const assert = require("node:assert/strict");
const {randomUUID} = require("node:crypto");
const {initializeApp,deleteApp} = require("firebase-admin/app");
const {getFirestore,Timestamp} = require("firebase-admin/firestore");
const {APP_CONTEXTS} = require("../src/notifications");
const {authorizeMobileInstallationCore,listMobileInstallationsCore,revokeMobileInstallationCore} = require("../src/subscription_mobile_devices");
const enabled = Boolean(process.env.FIRESTORE_EMULATOR_HOST);
let app,db;
test.before(()=>{if(enabled){app=initializeApp({projectId:"demo-hominode-devices"},"device-tests");db=getFirestore(app);}});
test.after(async()=>{if(app)await deleteApp(app);});
const appFor=(role,platform)=>({appId:Object.keys(APP_CONTEXTS).find(k=>APP_CONTEXTS[k].role===role&&APP_CONTEXTS[k].platform===platform)});
async function fixture(planId="essential",capacityOverrides={},schemaVersion=2){
  const communityId="C-"+randomUUID();
  const phone="+639171100000";
  const auth=()=>({uid:randomUUID(),token:{phone_number:phone,firebase:{sign_in_provider:"phone"}}});
  const admin=auth(), secondAdmin=auth(), security=auth(), superAdmin=auth();
  const batch=db.batch();
  batch.set(db.collection("communities").doc(communityId),{isActive:true});
  for(const a of [admin,secondAdmin,superAdmin])batch.set(db.collection("admins").doc(a.uid),{uid:a.uid,phoneNumber:phone,isActive:true,role:a===superAdmin?"superAdmin":"admin",authorizedCommunityIds:[communityId]});
  batch.set(db.collection("securityStaff").doc(security.uid),{uid:security.uid,phoneNumber:phone,isActive:true,role:"security",communityId});
  batch.set(db.collection("subscriptions").doc(communityId),{planId,capacityOverrides,schemaVersion});
  await batch.commit();
  const register=(installationId,role="admin",platform="android",actor=role==="admin"?admin:security)=>authorizeMobileInstallationCore({db,auth:actor,app:appFor(role,platform),data:{installationId,selectedCommunityId:communityId}});
  const list=(role="admin",actor=superAdmin)=>listMobileInstallationsCore({db,auth:actor,data:{communityId,role}});
  const revoke=(installationKey,actor=superAdmin)=>revokeMobileInstallationCore({db,auth:actor,data:{communityId,role:"admin",installationKey}});
  return {communityId,admin,secondAdmin,security,superAdmin,register,list,revoke};
}
const id=n=>"installation_"+String(n).padStart(8,"0");
test("Admin iOS and Android share two slots; same installation across accounts counts once; security has separate limit",{skip:!enabled},async()=>{
  const f=await fixture();
  const a=await f.register(id(1));
  const again=await f.register(id(1),"admin","android",f.secondAdmin);
  assert.equal(again.installationKey,a.installationKey);
  assert.equal(again.used,1);
  assert.equal((await f.register(id(2),"admin","ios")).used,2);
  await assert.rejects(f.register(id(3)),{code:"resource-exhausted"});
  await f.register(id(1),"security");
  await f.register(id(2),"security","ios");
  await assert.rejects(f.register(id(3),"security"),{code:"resource-exhausted"});
  assert.equal((await f.list()).used,2);
  assert.equal((await f.list("security")).used,2);
});
test("concurrent registrations cannot consume the same last slot",{skip:!enabled},async()=>{
  const f=await fixture("promotional",{maxAdminMobileDevices:1});
  const results=await Promise.allSettled([f.register(id(1)),f.register(id(2),"admin","ios")]);
  assert.equal(results.filter(r=>r.status==="fulfilled").length,1);
  assert.equal(results.find(r=>r.status==="rejected").reason.code,"resource-exhausted");
  assert.equal((await f.list()).used,1);
});
test("only Super Admin can list or revoke; revocation releases capacity and is idempotent",{skip:!enabled},async()=>{
  const f=await fixture("essential",{maxAdminMobileDevices:1});
  const a=await f.register(id(1));
  await assert.rejects(f.list("admin",f.admin),{code:"permission-denied"});
  await assert.rejects(f.revoke(a.installationKey,f.admin),{code:"permission-denied"});
  assert.equal((await f.revoke(a.installationKey)).alreadyRevoked,false);
  assert.equal((await f.revoke(a.installationKey)).alreadyRevoked,true);
  assert.equal((await f.list()).used,0);
  await assert.rejects(f.register(id(1)),{code:"permission-denied"});
  assert.equal((await f.register(id(2))).used,1);
  const events=await db.collection("subscriptionEvents").where("communityId","==",f.communityId).get();
  assert.equal(events.size,1);
});
test("premium unlimited, zero override, legacy and Super Admin exemptions",{skip:!enabled},async()=>{
  const p=await fixture("premium",{maxSecurityMobileDevices:0});
  for(let n=1;n<=3;n++)assert.equal((await p.register(id(n))).limit,null);
  await assert.rejects(p.register(id(1),"security"),{code:"resource-exhausted"});
  const l=await fixture("essential",{maxAdminMobileDevices:0},1);
  assert.equal((await l.register(id(1))).restricted,false);
  assert.equal((await p.register(id(9),"admin","android",p.superAdmin)).restricted,false);
});
test("wrong app, community or role cannot register",{skip:!enabled},async()=>{
  const f=await fixture();
  const call=(app,auth,data)=>authorizeMobileInstallationCore({db,app,auth,data});
  const data={installationId:id(1),selectedCommunityId:f.communityId};
  await assert.rejects(call(appFor("admin","web"),f.admin,data),{code:"permission-denied"});
  await assert.rejects(call(appFor("resident","android"),f.admin,data),{code:"permission-denied"});
  await assert.rejects(call(appFor("admin","android"),f.admin,{...data,selectedCommunityId:"other"}),{code:"permission-denied"});
  await assert.rejects(call(appFor("security","android"),f.admin,data),{code:"permission-denied"});
});

test("devices become inactive after 90 days, free capacity, and require an available slot to reactivate", {skip:!enabled}, async () => {
  const f = await fixture("essential", {maxAdminMobileDevices:1});
  const first = await f.register(id(11));
  const registry = db.collection("subscriptionDeviceRegistries").doc(f.communityId).collection("apps").doc("admin");
  await registry.update({
    ["installations."+first.installationKey+".lastLoginAt"]: Timestamp.fromMillis(Date.now()-91*24*60*60*1000),
  });
  const inactiveList = await f.list();
  assert.equal(inactiveList.used,0);
  assert.equal(inactiveList.installations.find(d=>d.installationKey===first.installationKey).status,"Inactive");
  const second = await f.register(id(12));
  assert.equal(second.used,1);
  await assert.rejects(f.register(id(11)),{code:"resource-exhausted"});
  await f.revoke(second.installationKey);
  assert.equal((await f.register(id(11))).used,1);
  const activeList = await f.list();
  assert.equal(activeList.installations.find(d=>d.installationKey===first.installationKey).status,"Active");
});
test("an account present in both staff role collections cannot authorize either app", {skip:!enabled}, async () => {
  const f = await fixture();
  await db.collection("securityStaff").doc(f.admin.uid).set({
    uid:f.admin.uid,phoneNumber:f.admin.token.phone_number,role:"security",isActive:true,communityId:f.communityId
  });
  await assert.rejects(f.register(id(21)),{code:"permission-denied"});
});

test("Single App: unified staff installations use existing role-specific limits and revocation", {skip:!enabled}, async () => {
  const f = await fixture("essential", {maxAdminMobileDevices:1, maxSecurityMobileDevices:1});
  const app = appFor("resident", "ios");
  const register = (role, auth, n) => authorizeMobileInstallationCore({db,auth,app,data:{
    installationId:id(n),selectedCommunityId:f.communityId,workspaceRole:role,
  }});
  const first = await register("admin",f.admin,51);
  assert.equal(first.used,1);
  assert.equal((await register("admin",f.admin,51)).installationKey,first.installationKey);
  await assert.rejects(f.register(id(52)),{code:"resource-exhausted"});
  await assert.rejects(register("admin",f.security,51),{code:"permission-denied"});
  assert.equal((await register("security",f.security,51)).used,1);
  await assert.rejects(register("security",f.security,52),{code:"resource-exhausted"});
  await f.revoke(first.installationKey);
  await assert.rejects(register("admin",f.admin,51),{code:"permission-denied"});
  assert.equal((await register("admin",f.admin,52)).used,1);
});

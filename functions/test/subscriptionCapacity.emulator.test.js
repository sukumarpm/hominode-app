const test = require("node:test");
const assert = require("node:assert/strict");
const {randomUUID} = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const {initializeApp,deleteApp} = require("firebase-admin/app");
const {getFirestore} = require("firebase-admin/firestore");
const {initializeTestEnvironment,assertFails,assertSucceeds} = require("@firebase/rules-unit-testing");
const {createFacilityCore} = require("../src/facility_creation");
const {createDirectoryRecordCore} = require("../src/staff_vendor_creation");
const {createBuildingCore} = require("../src/building_reconciliation");
const {createParkingSlotCore} = require("../src/parking_allocation");
const enabled = Boolean(process.env.FIRESTORE_EMULATOR_HOST);
const projectId = "demo-hominode-capacity";
let app,db,env;
test.before(async()=>{
  if (!enabled) return;
  app = initializeApp({projectId},"capacity-tests");
  db = getFirestore(app);
  env = await initializeTestEnvironment({projectId,firestore:{
    host:"127.0.0.1",port:Number(process.env.FIRESTORE_EMULATOR_HOST.split(":").pop()),
    rules:fs.readFileSync(path.join(__dirname,"../../firestore.rules"),"utf8")
  }});
});
test.after(async()=>{if(env) await env.cleanup(); if(app) await deleteApp(app);});
async function fixture(capacityOverrides={},schemaVersion=2){
  const suffix=randomUUID();
  const communityId="C-"+suffix, buildingId="B-"+suffix, uid="A-"+suffix;
  const phone="+639171100000";
  const auth={uid,token:{phone_number:phone,firebase:{sign_in_provider:"phone"}}};
  const batch=db.batch();
  batch.set(db.collection("communities").doc(communityId),{isActive:true});
  batch.set(db.collection("admins").doc(uid),{uid,role:"admin",isActive:true,phoneNumber:phone,authorizedCommunityIds:[communityId]});
  batch.set(db.collection("buildings").doc(buildingId),{communityId,name:"Tower",buildingName:"Tower"});
  batch.set(db.collection("subscriptions").doc(communityId),{schemaVersion,planId:"essential",status:"active",capacityOverrides});
  await batch.commit();
  const call=(core,data)=>core({db,auth,data:{...data,communityId}});
  const count=async name=>(await db.collection(name).where("communityId","==",communityId).get()).size;
  const facility= name=>call(createFacilityCore,{buildingId,name,type:"Hall",isFree:true,isAvailable:true,pricePerDay:0});
  const parking=slotNumber=>createParkingSlotCore({db,auth,data:{slotNumber,slotType:"Car",buildingId}});
  const staff=()=>call(createDirectoryRecordCore,{kind:"staff",fields:{name:"Worker",role:"Maintenance",phone:"12345"}});
  const vendor=()=>call(createDirectoryRecordCore,{kind:"vendor",fields:{businessName:"Service",category:"Maintenance",contactPerson:"Worker",phone:"12345"}});
  return {communityId,buildingId,uid,auth,call,count,facility,parking,staff,vendor};
}
test("concurrent actual facility creation cannot exceed one facility", {skip:!enabled},async()=>{
  const f=await fixture({maxFacilities:1});
  const results=await Promise.allSettled([f.facility("Hall A"),f.facility("Hall B")]);
  assert.equal(results.filter(x=>x.status==="fulfilled").length,1);
  assert.equal(results.find(x=>x.status==="rejected").reason.code,"resource-exhausted");
  assert.equal(await f.count("amenities"),1);
});
test("concurrent staff and vendor creation share the last available position",{skip:!enabled},async()=>{
  const f=await fixture({maxStaffVendors:2});
  await db.collection("securityStaff").doc(randomUUID()).set({communityId:f.communityId});
  const results=await Promise.allSettled([f.staff(),f.vendor()]);
  assert.equal(results.filter(x=>x.status==="fulfilled").length,1);
  assert.equal(results.find(x=>x.status==="rejected").reason.code,"resource-exhausted");
  assert.equal(await f.count("staff")+await f.count("vendors")+await f.count("securityStaff"),2);
});
test("concurrent actual parking slot creation cannot exceed the community limit",{skip:!enabled},async()=>{
  const f=await fixture({maxParkingSlots:1});
  const results=await Promise.allSettled([f.parking("P-1"),f.parking("P-2")]);
  assert.equal(results.filter(x=>x.status==="fulfilled").length,1);
  assert.equal(results.find(x=>x.status==="rejected").reason.code,"resource-exhausted");
  assert.equal(await f.count("parkingSlots"),1);
});
test("building creation exceeding unit capacity creates neither building nor flats",{skip:!enabled},async()=>{
  const f=await fixture({maxUnits:1});
  await assert.rejects(f.call(createBuildingCore,{name:"New Tower",floors:1,flatsPerFloor:2,totalFlats:2,flatBhkConfig:{}}),{code:"resource-exhausted"});
  assert.equal(await f.count("buildings"),1);
  assert.equal(await f.count("flats"),0);
});
test("direct commercial writes denied, legacy creation retained",{skip:!enabled},async()=>{
  const f=await fixture(), legacy=await fixture({},1);
  for (const [fixture,check] of [[f,assertFails],[legacy,assertSucceeds]]) {
    const client=env.authenticatedContext(fixture.uid,fixture.auth.token).firestore();
    const base={communityId:fixture.communityId};
    await check(client.collection("buildings").doc(randomUUID()).set({...base,name:"Tower"}));
    await check(client.collection("amenities").doc(randomUUID()).set({...base,buildingId:fixture.buildingId,name:"Hall",isFree:true,pricePerDay:0}));
    await check(client.collection("staff").doc(randomUUID()).set({...base,name:"Worker"}));
    await check(client.collection("vendors").doc(randomUUID()).set({...base,businessName:"Vendor"}));
    const flat = {
      ...base, buildingId:fixture.buildingId, status:"vacant",
      residentUserId:null, residentUid:null, residentIds:[]
    };
    await check(client.collection("flats").doc(randomUUID()).set(flat));
    await assertFails(client.collection("parkingSlots").doc(randomUUID()).set({
      ...base, buildingId:fixture.buildingId, slotNumber:"P-1"
    }));
    await assertFails(client.collection("securityStaff").doc(randomUUID()).set({
      ...base, uid:randomUUID(), role:"security", isActive:true
    }));
  }
});

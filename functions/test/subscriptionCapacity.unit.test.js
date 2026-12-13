const test = require("node:test");
const assert = require("node:assert/strict");
const {requireCommunityCapacity} = require("../src/subscription_capacity_guard");

function fixture(planId = "essential", counts = {}, capacityOverrides = {}, schemaVersion = 2) {
  const reads = [];
  const db = {collection: name => ({
    doc: id => ({name,id}),
    where: (field, op, value) => ({name,field,op,value}),
  })};
  const tx = {get: async ref => {
    reads.push(ref);
    if (ref.name === "subscriptions") {
      assert.equal(ref.id,"C");
      return {exists:planId !== null,data:()=>({planId,capacityOverrides,schemaVersion})};
    }
    assert.deepEqual([ref.field,ref.op,ref.value],["communityId","==","C"]);
    return {size:counts[ref.name] ?? 0};
  }};
  return {reads,check: additions => requireCommunityCapacity(db,tx,"C",additions)};
}
const exhausted = {code:"resource-exhausted"};

test("legacy or absent subscriptions preserve creation", async () => {
  for (const f of [fixture("plus",{flats:500},{},1),fixture(null,{flats:500})]) {
    await f.check({maxUnits:100});
    assert.equal(f.reads.length,1);
  }
});
test("essential and promotional allow exactly 300 units, reject excess", async () => {
  for (const plan of ["essential","promotional"]) {
    const f = fixture(plan,{flats:280});
    await f.check({maxBuildings:1,maxUnits:20});
    await assert.rejects(f.check({maxBuildings:1,maxUnits:21}),exhausted);
    assert.ok(!f.reads.some(r=>r.name==="buildings"));
  }
});
test("building overrides apply independently of unit limits", async () => {
  const f = fixture("essential",{buildings:29,flats:200},{maxBuildings:29});
  await assert.rejects(f.check({maxBuildings:1,maxUnits:4}),exhausted);
  await f.check({maxUnits:4});
});
test("facility and parking boundaries apply across the community", async () => {
  const f = fixture("essential",{amenities:2,parkingSlots:599});
  await f.check({maxFacilities:1,maxParkingSlots:1});
  await assert.rejects(f.check({maxFacilities:2}),exhausted);
  await assert.rejects(f.check({maxParkingSlots:2}),exhausted);
});
test("staff vendors and security share one capacity", async () => {
  const f = fixture("essential",{staff:8,vendors:4,securityStaff:6});
  await f.check({maxStaffVendors:2});
  await assert.rejects(f.check({maxStaffVendors:3}),exhausted);
  assert.ok(["staff","vendors","securityStaff"].every(name=>f.reads.some(r=>r.name===name)));
});
test("premium defaults unlimited but finite overrides are enforced", async () => {
  const f = fixture("premium",{flats:5000,amenities:200,staff:100},{maxFacilities:200});
  await f.check({maxUnits:100,maxStaffVendors:100});
  await assert.rejects(f.check({maxFacilities:1}),exhausted);
  assert.ok(!f.reads.some(r=>r.name==="flats"||r.name==="staff"));
});
test("explicit unlimited and zero overrides have distinct meaning", async () => {
  const f = fixture("essential",{flats:500},{maxUnits:null,maxFacilities:0});
  await f.check({maxUnits:100});
  await assert.rejects(f.check({maxFacilities:1}),exhausted);
});
test("reduced limits preserve existing records and permit non-growth edits", async () => {
  const f = fixture("essential",{flats:310,amenities:5},{maxUnits:300,maxFacilities:3});
  await f.check({maxUnits:-2,maxFacilities:0});
  await assert.rejects(f.check({maxUnits:1}),exhausted);
  await assert.rejects(f.check({maxFacilities:1}),exhausted);
});

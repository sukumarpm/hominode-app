const test = require('node:test');
const assert = require('node:assert/strict');
const {Timestamp} = require('firebase-admin/firestore');
const {buildCommercialRecord} = require('../src/subscription_commercial_record');
const {requireNewBillGeneration} = require('../src/subscription_billing_guard');
const {createAmenityBookingCore} = require('../src/amenity_booking');

const now = Date.now();
const day = 86400000;
const pricing = {annualPricesMinor: {essential: 1200000, premium: 2400000}};
function record(planId, paid = false, extended = false) {
  const r = buildCommercialRecord({planId, startsAtMs: now - day}, pricing);
  r.status = 'active';
  r.startsAt = Timestamp.fromMillis(r.startsAtMs);
  r.endsAt = r.endsAtMs === null ? null : Timestamp.fromMillis(r.endsAtMs);
  if (r.obligations.length) {
    if (paid) r.obligations[0].verifiedPaidMinor = r.obligations[0].amountMinor;
    if (extended) r.obligations[0].extendedDueAtMs = now + day;
  }
  return r;
}
function store(subscription, price = 250) {
  const records = {
    'subscriptions/C': subscription,
    'users/r': {uid:'r', role:'resident', communityId:'C', approvalStatus:'approved',
      isActive:true, status:'active', residentType:'tenant', identityVerified:true,
      identityVerificationStatus:'verified', flatId:'F', buildingId:'B'},
    'communities/C': {isActive:true, timeZone:'Asia/Kolkata'},
    'amenities/pool': {communityId:'C', isAvailable:true, timeSlots:['08:00 AM - 09:00 AM'],
      maxCapacity:1, isFree:price === 0, pricePerDay:price},
  };
  const writes = [];
  const query = {where: () => query, orderBy: () => query, limit: () => query};
  const tx = {
    get: async ref => ref === query ? {docs:[], empty:true, forEach:()=>{}} :
      {exists: records[ref.path] != null, data:()=>records[ref.path]},
    set: (...args)=>writes.push(args),
    create: (...args)=>writes.push(args),
  };
  const db = {collection: name => ({doc: id => ({path: name+'/'+(id || 'new'), id:id || 'new'}),
    where:()=>query}), runTransaction: fn=>fn(tx)};
  return {db, tx, writes};
}

test('billing guard preserves legacy and promotional access', async () => {
  for (const r of [null, {schemaVersion:1, planId:'plus'}, record('promotional')]) {
    const {db,tx} = store(r);
    await requireNewBillGeneration(db,tx,'C',now);
  }
});
test('billing guard blocks overdue and restores after payment or extension', async () => {
  const {db,tx} = store(record('essential'));
  await assert.rejects(requireNewBillGeneration(db,tx,'C',now), {code:'failed-precondition'});
  for (const r of [record('essential',true), record('essential',false,true)]) {
    const s = store(r);
    await requireNewBillGeneration(s.db,s.tx,'C',now);
  }
});
test('billing guard blocks at contract end even if paid', async () => {
  const r = record('premium',true);
  const {db,tx} = store(r);
  await assert.rejects(requireNewBillGeneration(db,tx,'C',r.endsAtMs), {code:'failed-precondition'});
});
const bookingData = {amenityId:'pool', dateMs:now+3*day, timeSlot:'08:00 AM - 09:00 AM'};
for (const [name,r] of [
  ['essential',record('essential',true)],
  ['promotional',record('promotional')],
  ['overdue premium',record('premium')],
]) {
  test(name+' rejects new paid reservation without writes', async () => {
    const {db,writes} = store(r);
    await assert.rejects(createAmenityBookingCore({db,auth:{uid:'r'},data:bookingData,now:()=>now}),
      {code:'failed-precondition',message:/New paid facility bookings/});
    assert.equal(writes.length,0);
  });
}
test('overdue premium permits free reservation', async () => {
  const {db,writes} = store(record('premium'),0);
  const result = await createAmenityBookingCore({db,auth:{uid:'r'},data:bookingData,now:()=>now});
  assert.equal(result.status,'confirmed');
  assert.equal(writes.length,2);
});
test('paid, extended and legacy premium-equivalent plans allow paid reservations', async () => {
  for (const r of [record('premium',true),record('premium',false,true),
      {schemaVersion:1,planId:'plus',status:'active',startsAt:null,endsAt:null}]) {
    const {db,writes} = store(r);
    const result = await createAmenityBookingCore({db,auth:{uid:'r'},data:bookingData,now:()=>now});
    assert.equal(result.status,'pending');
    assert.equal(result.amountMinor,25000);
    assert.equal(writes.length,2);
  }
});

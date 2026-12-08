const test=require('node:test');
const assert=require('node:assert/strict');
const {Timestamp}=require('firebase-admin/firestore');
const {fixture,auth}=require('./helpers/facility_payment_fixture');
const {rescheduleAmenityBookingCore:move}=require('../src/amenity_booking');
async function setup(){const f=await fixture();await f.ref(`amenities/${f.M}`).update({timeSlots:['10:00 AM - 11:00 AM','11:00 AM - 12:00 PM']});
  return {...f,move:(bookingId,patch={},caller=auth(f.R))=>move({db:f.db,auth:caller,now:f.now,data:{bookingId,dateMs:f.now(),timeSlot:'11:00 AM - 12:00 PM',...patch}})};}
const finances=f=>[...f.db.values].filter(([path])=>/^(bills|payment|residentCredit|residentFinancial|invoice|audit)/.test(path));
test('resident cancellation rejects at booking start and leaves paid records intact before start',async()=>{
  const f=await setup(),b=await f.create();await f.verify(b.bookingId);const before=finances(f);
  await f.cancel(b.bookingId);assert.deepEqual(finances(f).filter(([p])=>!p.startsWith('auditLogs/')),before.filter(([p])=>!p.startsWith('auditLogs/')));assert.equal((await f.read(`bookings/${b.bookingId}`)).cancellationStatus,'requested');await f.adminCancel(b.bookingId);
  const b2=await f.create();await f.verify(b2.bookingId);f.clock(Date.parse('2030-01-15T02:00:00Z'));
  await assert.rejects(f.cancel(b2.bookingId),/Only upcoming/);assert.equal((await f.read(`bookings/${b2.bookingId}`)).status,'confirmed');
});
test('unpaid move is rejected without changing identity, amount or original deadline',async()=>{
 const f=await setup(),b=await f.create(),original=await f.read(`bookings/${b.bookingId}`);f.clock(f.now()+1200000);await assert.rejects(f.move(b.bookingId),/verified payment/);assert.deepEqual(await f.read(`bookings/${b.bookingId}`),original);assert.equal(finances(f).length,0);
});
test('paid move preserves bill, receipt, allocations, credit and booking financial links',async()=>{
  const f=await setup(),b=await f.create();await f.verify(b.bookingId);const before=finances(f);const original=await f.read(`bookings/${b.bookingId}`);
  await f.move(b.bookingId);assert.deepEqual(finances(f),before);
  const current=await f.read(`bookings/${b.bookingId}`);
  for(const key of ['facilityBillId','facilityTransactionId','facilitySettlementId','paymentStatus','status']) assert.equal(current[key],original[key]);
  assert.equal(current.timeSlot,'11:00 AM - 12:00 PM');
  assert.equal((await f.availability()).dates['2030-01-15'].slots['10:00 AM - 11:00 AM'].available,true);
});
test('unavailable or repriced move leaves the original reservation untouched',async()=>{
  const f=await setup(),b=await f.create();await f.verify(b.bookingId);await f.create({timeSlot:'11:00 AM - 12:00 PM'});const original=await f.read(`bookings/${b.bookingId}`);
  await assert.rejects(f.move(b.bookingId),/already|available|booked/i);assert.deepEqual(await f.read(`bookings/${b.bookingId}`),original);
  await f.ref(`amenities/${f.M}`).update({pricePerDay:300});
  await assert.rejects(f.move(b.bookingId),/same total/);assert.deepEqual(await f.read(`bookings/${b.bookingId}`),original);
});
test('rescheduling rejects foreign residents, Admin callers, field overrides and expired holds',async()=>{
  const f=await setup(),b=await f.create();
  for(const caller of [null,auth('foreign'),auth(f.A)])await assert.rejects(f.move(b.bookingId,{},caller));
  await assert.rejects(f.move(b.bookingId,{amenityId:'different'}),/Unexpected field/i);
  f.clock(b.reservationExpiresAtMs);await assert.rejects(f.move(b.bookingId),/eligible/);
});
test('an unpaid move to an earlier start is rejected without changing deadline',async()=>{
  const f=await setup();await f.ref(`amenities/${f.M}`).update({timeSlots:['10:00 AM - 11:00 AM','8:30 AM - 9:00 AM']});
  const b=await f.create();await assert.rejects(f.move(b.bookingId,{timeSlot:'8:30 AM - 9:00 AM'}),/verified payment/);assert.equal((await f.read(`bookings/${b.bookingId}`)).reservationExpiresAt.toMillis(),b.reservationExpiresAtMs);
});
test('package rescheduling preserves original validity and rejects movement beyond it',async()=>{
  const f=await setup();await f.ref(`amenities/${f.M}`).update({hasSubscriptionPackages:true,subscriptionPackages:{Weekly:250}});
  const b=await f.create({bookingType:'weekly'});await f.verify(b.bookingId);const original=await f.read(`bookings/${b.bookingId}`);
  await f.move(b.bookingId,{dateMs:f.now()+86400000});const current=await f.read(`bookings/${b.bookingId}`);
  for(const key of ['subscriptionStartDate','subscriptionEndDate','validityDays'])assert.deepEqual(current[key],original[key]);
  await assert.rejects(f.move(b.bookingId,{dateMs:f.now()+8*86400000}),/original package validity/);
});
test('legacy future-day bookings can move or cancel without adding financial linkage',async()=>{
  const f=await setup();await f.ref(`amenities/${f.M}`).update({isFree:true,pricePerDay:0});const b=await f.create();
  const original=await f.read(`bookings/${b.bookingId}`);delete original.facilityFinancialVersion;delete original.amountMinor;
  original.date=Timestamp.fromMillis(f.now()+86400000);original.bookingDateKey='2030-01-16';delete original.bookingStartAt;
  await f.ref(`bookings/${b.bookingId}`).set(original);
  await f.move(b.bookingId);assert.equal((await f.read(`bookings/${b.bookingId}`)).facilityFinancialVersion,undefined);
  await f.cancel(b.bookingId);assert.equal(finances(f).length,0);
});

test('rescheduling checks the entire original group against remaining target capacity',async()=>{
  const f=await setup();await f.ref(`amenities/${f.M}`).update({allowMultipleBookings:true,maxCapacity:5});
  const group=await f.create({numberOfPeople:4});await f.verify(group.bookingId);
  const other=await f.create({timeSlot:'11:00 AM - 12:00 PM',numberOfPeople:2});
  const original=await f.read(`bookings/${group.bookingId}`),before=finances(f);
  await assert.rejects(f.move(group.bookingId),/capacity/i);
  assert.deepEqual(await f.read(`bookings/${group.bookingId}`),original);
  assert.deepEqual(finances(f),before);
  await f.cancel(other.bookingId);await f.move(group.bookingId);
  assert.equal((await f.read(`bookings/${group.bookingId}`)).numberOfPeople,4);
  const slots=(await f.availability()).dates['2030-01-15'].slots;
  assert.equal(slots['11:00 AM - 12:00 PM'].totalPersonsBooked,4);
});

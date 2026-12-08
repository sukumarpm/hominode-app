const {randomUUID} = require('node:crypto');
const {createAmenityBookingCore, getAmenityAvailabilityCore, cancelAmenityBookingCore} = require('../../src/amenity_booking');
const {verifyFacilityPaymentCore, expireAmenityReservationCore, cancelAdminAmenityBookingCore} = require('../../src/facility_payment');
const {sosStore} = require('./sos_store');
const phone = '+639171234567';
const auth = uid => ({uid, token: {phone_number: phone, firebase: {sign_in_provider: 'phone'}}});
async function fixture(database) {
  const db = database || sosStore(), suffix = randomUUID().slice(0, 8);
  const C = `C-${suffix.toUpperCase()}`, R = `r-${suffix}`, A = `a-${suffix}`, F = `flat-${suffix}`, B = `building-${suffix}`, M = `amenity-${suffix}`;
  const code = `FC-${suffix.toUpperCase()}`;
  let clock = Date.parse('2030-01-15T00:00:00Z'); // 08:00 Manila
  const now = () => clock;
  const seed = {
    [`communities/${C}`]: {isActive:true, timeZone:'Asia/Manila', communityCode:code, name:'Community'},
    [`communityInvoiceCodes/${code}`]: {schemaVersion:1, communityId:C, communityCode:code},
    [`admins/${A}`]: {uid:A, role:'admin', phoneNumber:phone, isActive:true, authorizedCommunityIds:[C]},
    [`users/${R}`]: {uid:R, role:'resident', phoneNumber:phone, communityId:C, flatId:F, buildingId:B,
      isActive:true, status:'active', approvalStatus:'approved', residentType:'tenant', ownershipType:'tenant',
      identityVerified:true, identityVerificationStatus:'verified'},
    [`flats/${F}`]: {communityId:C, buildingId:B, status:'occupied', residentUserId:R, flatLabel:'A-101'},
    [`buildings/${B}`]: {communityId:C},
    [`subscriptions/${C}`]: {planId:'plus', status:'active'},
    [`amenities/${M}`]: {communityId:C, name:'Pool', isAvailable:true, timeSlots:['10:00 AM - 11:00 AM'],
      allowMultipleBookings:false, maxCapacity:4, isFree:false, pricePerDay:250},
  };
  const ref = path => {const parts = path.split('/'); return db.collection(parts.slice(0,-1).join('/')).doc(parts.at(-1));};
  for (const [path,value] of Object.entries(seed)) await ref(path).set(value);
  const dateMs = Date.parse('2030-01-15T00:00:00Z');
  const create = (patch={}) => createAmenityBookingCore({db, auth:auth(R), now, data:{amenityId:M,dateMs,timeSlot:'10:00 AM - 11:00 AM',...patch}});
  const verify = (bookingId, patch={}, caller=auth(A)) => verifyFacilityPaymentCore({db,auth:caller,now,
    data:{bookingId,amountMinor:25000,paymentMethod:'cash',receivedAtMs:Date.parse('2030-01-15T00:00:00Z'),paymentReceived:true,...patch}});
  return {db,C,R,A,F,B,M,now,ref,create,verify,auth,clock:value=> {clock=value;},
    read:async path => (await ref(path).get()).data(),
    availability:()=>getAmenityAvailabilityCore({db,auth:auth(R),now,data:{amenityId:M,startDateMs:dateMs,endDateMs:dateMs}}),
    cancel:bookingId=>cancelAmenityBookingCore({db,auth:auth(R),now,data:{bookingId,reason:'Resident cancellation'}}),
    adminCancel:bookingId=>cancelAdminAmenityBookingCore({db,auth:auth(A),now,data:{bookingId}}),
    expire:bookingId=>expireAmenityReservationCore({db,auth:auth(R),now,data:{bookingId}})};
}
module.exports = {fixture,auth};

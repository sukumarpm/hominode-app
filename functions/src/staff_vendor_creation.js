"use strict";
const {FieldValue, Timestamp} = require("firebase-admin/firestore");
const {RegistrationError} = require("./register_resident");
const {requireOperationalAdmin} = require("./resident_identity");
const {requireCommunityCapacity} = require("./subscription_capacity_guard");

const invalid = message => {throw new RegistrationError("invalid-argument", message);};
const common = ["phone","email","address","aadharNumber","photoUrl","aadharFrontUrl","aadharBackUrl"];
const staff = ["name","role","emergencyContact","emergencyPhone","joiningDateMs","salary"];
const vendor = ["businessName","category","contactPerson","contractStartDateMs","contractEndDateMs","services"];
const qr = ["name","role","buildingId","gateName","shiftTiming"];
function documentId(value) {
  if (typeof value !== "string" || !value.trim() || value !== value.trim() ||
      value.includes("/") || value === "." || value === ".." || Buffer.byteLength(value) > 128)
    invalid("Invalid document identifier.");
  return value;
}
function validateDirectoryCreation(data) {
  if (!data || typeof data !== "object" || Array.isArray(data)) invalid("Invalid directory request.");
  const {kind, communityId, recordId, fields} = data;
  if (Object.keys(data).some(k => !["kind","communityId","recordId","fields"].includes(k)) ||
      !["staff","vendor","qrStaff"].includes(kind) ||
      !fields || typeof fields !== "object" || Array.isArray(fields)) invalid("Invalid directory request.");
  const cid = documentId(communityId);
  if (recordId != null && kind !== "qrStaff") invalid("Only QR staff accepts a preallocated identifier.");
  const allowed = new Set([...common,...(kind === "vendor" ? vendor : kind === "qrStaff" ? qr : staff)]);
  if (Object.keys(fields).some(k => !allowed.has(k))) invalid("Unsupported directory field.");
  const required = kind === "vendor" ? ["businessName","category","contactPerson","phone"] :
    kind === "qrStaff" ? ["name","role","phone","buildingId","gateName","shiftTiming"] : ["name","role","phone"];
  for (const key of required) if (typeof fields[key] !== "string" || !fields[key].trim()) invalid(key+" is required.");
  const clean = {};
  for (const [key,value] of Object.entries(fields)) {
    if (key.endsWith("DateMs")) {
      if (value !== null && (!Number.isSafeInteger(value) || value < 0 || value > 253402300799999)) invalid("Invalid date.");
      clean[key.slice(0,-2)] = value === null ? null : Timestamp.fromMillis(value);
    } else if (key === "salary") {
      if (value !== null && (typeof value !== "number" || !Number.isFinite(value) || value < 0)) invalid("Invalid salary.");
      clean[key] = value;
    } else if (key === "services") {
      if (!Array.isArray(value) || value.some(v => typeof v !== "string")) invalid("Invalid services.");
      clean[key] = value;
    } else {
      if (value !== null && typeof value !== "string") invalid("Invalid "+key+".");
      clean[key] = value;
    }
  }
  if (kind === "qrStaff") documentId(clean.buildingId);
  return {kind,communityId:cid,recordId:recordId == null ? null : documentId(recordId),fields:clean};
}
async function createDirectoryRecordCore({db,auth,data}) {
  const input = validateDirectoryCreation(data);
  const {kind,communityId,fields} = input;
  const collection = db.collection(kind === "vendor" ? "vendors" : "staff");
  const ref = input.recordId === null ? collection.doc() : collection.doc(input.recordId);
  return db.runTransaction(async tx => {
    const actor = await requireOperationalAdmin(db,auth,communityId,tx);
    if (kind === "qrStaff") {
      const building = await tx.get(db.collection("buildings").doc(fields.buildingId));
      if (!building.exists || building.data().communityId !== communityId)
        throw new RegistrationError("permission-denied","Building is outside the selected community.");
    }
    await requireCommunityCapacity(db,tx,communityId,{maxStaffVendors:1});
    const defaults = kind === "vendor" ? {rating:0,totalServices:0,status:"active",services:[]} :
      kind === "qrStaff" ? {staffId:ref.id,qrCodeUrl:"",status:"active"} :
      {status:"pending",lastCheckIn:null,lastCheckOut:null};
    tx.create(ref,{...defaults,...fields,communityId,adminId:actor.uid,
      createdAt:FieldValue.serverTimestamp(),updatedAt:FieldValue.serverTimestamp()});
    return {recordId:ref.id};
  });
}
module.exports = {createDirectoryRecordCore,validateDirectoryCreation};

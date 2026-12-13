"use strict";
const crypto = require("node:crypto");
const {FieldValue} = require("firebase-admin/firestore");
const {RegistrationError, verifiedPhoneAuth} = require("./register_resident");
const {APP_CONTEXTS} = require("./notifications");
const {resolveCommercialCapacity} = require("./subscription_commercial_plans");

function installationKey(context, installationId) {
  return crypto.createHash("sha256").update(context.firebaseAppId+"|"+installationId).digest("hex");
}
async function authorizeMobileInstallationCore({db,auth,app,data}) {
  const {uid,phoneNumber} = verifiedPhoneAuth(auth);
  const context = APP_CONTEXTS[app?.appId];
  if (!context || !["admin","security"].includes(context.role) || !["android","ios"].includes(context.platform))
    throw new RegistrationError("permission-denied","This application does not use mobile installation authorization.");
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      Object.keys(data).some(k=>!["installationId","selectedCommunityId"].includes(k)) ||
      typeof data.installationId !== "string" || !/^[A-Za-z0-9_-]{16,128}$/.test(data.installationId))
    throw new RegistrationError("invalid-argument","A valid installation ID is required.");
  const key = installationKey({...context,firebaseAppId:app.appId},data.installationId);
  return db.runTransaction(async tx=>{
    const profile = await tx.get(db.collection(context.role==="admin"?"admins":"securityStaff").doc(uid));
    const p = profile.data();
    if (!profile.exists || p.uid!==uid || p.phoneNumber!==phoneNumber || p.isActive!==true)
      throw new RegistrationError("permission-denied","An active verified profile is required.");
    if (context.role==="admin" && p.role==="superAdmin") return {authorized:true,restricted:false};
    if (p.role!==context.role) throw new RegistrationError("permission-denied","Application role mismatch.");
    const communities = context.role==="admin" ? p.authorizedCommunityIds : [p.communityId];
    const communityId = data.selectedCommunityId ?? (communities?.length===1?communities[0]:null);
    if (!Array.isArray(communities) || typeof communityId!=="string" || !communityId || communityId.includes("/") ||
        !communities.includes(communityId)) throw new RegistrationError("permission-denied","Select an authorized community.");
    const community = await tx.get(db.collection("communities").doc(communityId));
    if (!community.exists || community.data().isActive!==true)
      throw new RegistrationError("failed-precondition","Community unavailable.");
    const subscription = await tx.get(db.collection("subscriptions").doc(communityId));
    if (!subscription.exists || subscription.data().schemaVersion!==2)
      return {authorized:true,restricted:false,communityId};
    const record = subscription.data();
    const limits = resolveCommercialCapacity(record.planId,record.capacityOverrides);
    const limit = limits[context.role==="admin"?"maxAdminMobileDevices":"maxSecurityMobileDevices"];
    // A single per-community/app document serializes additions even when empty.
    const ref = db.collection("subscriptionDeviceRegistries").doc(communityId).collection("apps").doc(context.role);
    const snapshot = await tx.get(ref);
    const devices = snapshot.exists ? snapshot.data().installations || {} : {};
    const existing = devices[key];
    if (existing?.revoked===true)
      throw new RegistrationError("permission-denied","This installation was revoked. Contact your Super Admin.");
    const used = Object.values(devices).filter(d=>d.revoked!==true).length;
    if (!existing && limit!==null && used>=limit)
      throw new RegistrationError("resource-exhausted","Mobile installation limit reached. Contact your Super Admin.");
    if (!existing) tx.set(ref,{communityId,role:context.role,installations:{...devices,[key]:{
      platform:context.platform,registeredBy:uid,registeredAt:FieldValue.serverTimestamp(),revoked:false
    }}},{merge:true});
    return {authorized:true,restricted:limit!==null,communityId,installationKey:key,limit,used:used+(existing?0:1)};
  });
}
function validateManagementInput(data, revoke = false) {
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      Object.keys(data).some(k=>!(revoke?["communityId","role","installationKey"]:["communityId","role"]).includes(k)) ||
      typeof data.communityId !== "string" || !data.communityId.trim() ||
      data.communityId !== data.communityId.trim() || data.communityId.includes("/") ||
      [".",".."].includes(data.communityId) || !["admin","security"].includes(data.role) ||
      (revoke && (typeof data.installationKey !== "string" || !/^[a-f0-9]{64}$/.test(data.installationKey))))
    throw new RegistrationError("invalid-argument","Invalid installation management request.");
  return data;
}
async function requireDeviceManager(db,tx,auth,communityId) {
  const {uid,phoneNumber}=verifiedPhoneAuth(auth);
  const admin=await tx.get(db.collection("admins").doc(uid));
  const p=admin.data();
  if (!admin.exists || p.uid!==uid || p.phoneNumber!==phoneNumber || p.role!=="superAdmin" || p.isActive!==true)
    throw new RegistrationError("permission-denied","An active Super Admin is required.");
  const community=await tx.get(db.collection("communities").doc(communityId));
  if (!community.exists) throw new RegistrationError("not-found","Community not found.");
  const subscription=await tx.get(db.collection("subscriptions").doc(communityId));
  if (!subscription.exists || subscription.data().schemaVersion!==2)
    throw new RegistrationError("failed-precondition","A commercial subscription is required.");
  return {uid,subscription:subscription.data()};
}
async function listMobileInstallationsCore({db,auth,data}) {
  const {communityId,role}=validateManagementInput(data);
  return db.runTransaction(async tx=>{
    const {subscription}=await requireDeviceManager(db,tx,auth,communityId);
    const ref=db.collection("subscriptionDeviceRegistries").doc(communityId).collection("apps").doc(role);
    const snapshot=await tx.get(ref);
    const devices=snapshot.exists?snapshot.data().installations||{}:{};
    const limit=resolveCommercialCapacity(subscription.planId,subscription.capacityOverrides)[role==="admin"?"maxAdminMobileDevices":"maxSecurityMobileDevices"];
    const installations=Object.entries(devices).map(([installationKey,d])=>({
      installationKey,platform:d.platform,registeredBy:d.registeredBy,
      registeredAtMs:d.registeredAt?.toMillis()??null,revoked:d.revoked===true,
      revokedAtMs:d.revokedAt?.toMillis()??null,revokedBy:d.revokedBy??null
    }));
    return {communityId,role,limit,used:installations.filter(d=>!d.revoked).length,installations};
  });
}
async function revokeMobileInstallationCore({db,auth,data}) {
  const {communityId,role,installationKey}=validateManagementInput(data,true);
  return db.runTransaction(async tx=>{
    const {uid}=await requireDeviceManager(db,tx,auth,communityId);
    const ref=db.collection("subscriptionDeviceRegistries").doc(communityId).collection("apps").doc(role);
    const snapshot=await tx.get(ref);
    const device=snapshot.exists?snapshot.data().installations?.[installationKey]:null;
    if (!device) throw new RegistrationError("not-found","Installation not found.");
    if (device.revoked===true) return {revoked:true,alreadyRevoked:true};
    tx.update(ref,{
      ["installations."+installationKey+".revoked"]:true,
      ["installations."+installationKey+".revokedAt"]:FieldValue.serverTimestamp(),
      ["installations."+installationKey+".revokedBy"]:uid
    });
    tx.create(db.collection("subscriptionEvents").doc(),{
      communityId,subscriptionId:communityId,type:"mobile_installation_revoked",
      actorUid:uid,actorRole:"superAdmin",role,installationKey,schemaVersion:2,
      createdAt:FieldValue.serverTimestamp()
    });
    return {revoked:true,alreadyRevoked:false};
  });
}
module.exports={authorizeMobileInstallationCore,installationKey,listMobileInstallationsCore,revokeMobileInstallationCore};

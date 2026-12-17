"use strict";
const crypto = require("node:crypto");
const {FieldValue} = require("firebase-admin/firestore");
const {RegistrationError, verifiedPhoneAuth} = require("./register_resident");
const {resolveAppContext} = require("./app_context");
const {resolveCommercialCapacity} = require("./subscription_commercial_plans");

const DEVICE_INACTIVITY_MS = 90 * 24 * 60 * 60 * 1000;

function timestampMillis(value) {
  if (value && typeof value.toMillis === "function") return value.toMillis();
  if (value instanceof Date) return value.getTime();
  return Number.isFinite(value) ? value : null;
}

function deviceIsInactive(device, now = Date.now()) {
  if (device?.inactive === true) return true;
  const lastLogin = timestampMillis(device?.lastLoginAt) ??
    timestampMillis(device?.registeredAt);
  return lastLogin !== null && now - lastLogin >= DEVICE_INACTIVITY_MS;
}

function installationKey(context, installationId) {
  return crypto.createHash("sha256").update(context.firebaseAppId+"|"+installationId).digest("hex");
}
async function authorizeMobileInstallationCore({db,auth,app,data}) {
  const {uid,phoneNumber} = verifiedPhoneAuth(auth);
  const context = resolveAppContext(app, data?.workspaceRole);
  if (!context || !["admin","security"].includes(context.role) || !["android","ios"].includes(context.platform))
    throw new RegistrationError("permission-denied","This application does not use mobile installation authorization.");
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      Object.keys(data).some(k=>!["installationId","selectedCommunityId","workspaceRole"].includes(k)) ||
      typeof data.installationId !== "string" || !/^[A-Za-z0-9_-]{16,128}$/.test(data.installationId))
    throw new RegistrationError("invalid-argument","A valid installation ID is required.");
  const key = installationKey(context,data.installationId);
  return db.runTransaction(async tx=>{
    const profile = await tx.get(db.collection(context.role==="admin"?"admins":"securityStaff").doc(uid));
    const oppositeProfile = await tx.get(db.collection(context.role==="admin"?"securityStaff":"admins").doc(uid));
    const p = profile.data();
    if (!profile.exists || p.uid!==uid || p.phoneNumber!==phoneNumber || p.isActive!==true)
      throw new RegistrationError("permission-denied","An active verified profile is required.");
    if (oppositeProfile.exists)
      throw new RegistrationError("permission-denied","This phone account is already registered for the other staff role.");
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

    const now = Date.now();
    const nextDevices = {...devices};
    for (const [deviceKey, device] of Object.entries(devices)) {
      if (device.revoked !== true && deviceIsInactive(device, now)) {
        nextDevices[deviceKey] = {...device,inactive:true};
      }
    }
    const usedBeforeCurrent = Object.entries(nextDevices).filter(([deviceKey, device]) =>
      deviceKey !== key && device.revoked !== true && device.inactive !== true
    ).length;
    const existingIsInactive = existing ? deviceIsInactive(existing, now) : false;
    if ((!existing || existingIsInactive) && limit!==null && usedBeforeCurrent>=limit)
      throw new RegistrationError("resource-exhausted","Mobile installation limit reached. Contact your Super Admin.");

    const timestamp = FieldValue.serverTimestamp();
    nextDevices[key] = {
      ...(existing || {}),
      platform:context.platform,
      registeredBy:existing?.registeredBy ?? uid,
      registeredAt:existing?.registeredAt ?? timestamp,
      lastLoginAt:timestamp,
      inactive:false,
      revoked:false
    };
    tx.set(ref,{communityId,role:context.role,installations:nextDevices},{merge:true});
    const used = Object.values(nextDevices).filter(d=>d.revoked!==true && d.inactive!==true).length;
    return {authorized:true,restricted:limit!==null,communityId,installationKey:key,limit,used};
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
    const now=Date.now();
    const nextDevices={...devices};
    for (const [installationKey,device] of Object.entries(devices)) {
      if (device.revoked!==true && deviceIsInactive(device,now)) {
        nextDevices[installationKey]={...device,inactive:true};
      }
    }
    if (snapshot.exists && Object.keys(nextDevices).some(key=>nextDevices[key]!==devices[key])) {
      tx.set(ref,{installations:nextDevices},{merge:true});
    }
    const limit=resolveCommercialCapacity(subscription.planId,subscription.capacityOverrides)[role==="admin"?"maxAdminMobileDevices":"maxSecurityMobileDevices"];
    const installations=Object.entries(nextDevices).map(([installationKey,d])=>({
      installationKey,platform:d.platform,registeredBy:d.registeredBy,
      registeredAtMs:timestampMillis(d.registeredAt),lastActiveAtMs:timestampMillis(d.lastLoginAt),
      inactive:d.revoked!==true && deviceIsInactive(d,now),
      status:d.revoked===true?"Revoked":deviceIsInactive(d,now)?"Inactive":"Active",
      revoked:d.revoked===true,
      revokedAtMs:timestampMillis(d.revokedAt),revokedBy:d.revokedBy??null
    }));
    return {communityId,role,limit,used:installations.filter(d=>d.status==="Active").length,installations};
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

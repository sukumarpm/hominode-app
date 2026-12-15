"use strict";

const {FieldValue} = require("firebase-admin/firestore");
const {RegistrationError, verifiedPhoneAuth} = require("./register_resident");
const {normalizeCommunityId} = require("./tenant_management");

const fail = (code, message) => { throw new RegistrationError(code, message); };
const text = (value, max) => typeof value === "string" ? value.trim().slice(0, max) : "";

function validateConfig(data) {
  const allowed = ["upi", "bank"];
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      Object.keys(data).some(key => !allowed.includes(key)) ||
      !data.upi || !data.bank ||
      Object.keys(data.upi).some(key => !["enabled", "vpa", "payeeName"].includes(key)) ||
      Object.keys(data.bank).some(key => !["enabled", "accountHolderName", "bankName", "accountNumber", "ifsc", "branchName"].includes(key))) {
    fail("invalid-argument", "Invalid subscription payment configuration.");
  }
  const upi = {
    enabled: data.upi.enabled === true,
    vpa: text(data.upi.vpa, 120),
    payeeName: text(data.upi.payeeName, 120),
  };
  const bank = {
    enabled: data.bank.enabled === true,
    accountHolderName: text(data.bank.accountHolderName, 120),
    bankName: text(data.bank.bankName, 120),
    accountNumber: text(data.bank.accountNumber, 40),
    ifsc: text(data.bank.ifsc, 11).toUpperCase(),
    branchName: text(data.bank.branchName, 120),
  };
  if (data.upi.enabled !== true && data.upi.enabled !== false ||
      data.bank.enabled !== true && data.bank.enabled !== false) {
    fail("invalid-argument", "Choose whether each payment method is enabled.");
  }
  if (upi.enabled && (!/^[A-Za-z0-9._-]{2,100}@[A-Za-z0-9.-]{2,50}$/.test(upi.vpa) || !upi.payeeName)) {
    fail("invalid-argument", "Enter a valid UPI ID and payee name.");
  }
  if (bank.enabled && (!bank.accountHolderName || !bank.bankName ||
      !/^[A-Z0-9]{6,40}$/.test(bank.accountNumber) ||
      !/^[A-Z]{4}0[A-Z0-9]{6}$/.test(bank.ifsc))) {
    fail("invalid-argument", "Enter valid bank account holder, bank, account number and IFSC details.");
  }
  if (!upi.enabled && !bank.enabled) {
    fail("invalid-argument", "Enable at least one subscription payment method.");
  }
  return {upi, bank};
}

async function getSubscriptionPaymentConfigCore({db, auth, data}) {
  const {uid, phoneNumber} = verifiedPhoneAuth(auth);
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      Object.keys(data).length !== 1 || typeof data.communityId !== "string") {
    fail("invalid-argument", "A valid community ID is required.");
  }
  const communityId = normalizeCommunityId(data.communityId);
  if (!communityId || communityId !== data.communityId) fail("invalid-argument", "Invalid community ID.");
  const snapshot = await db.collection("admins").doc(uid).get();
  const profile = snapshot.data();
  if (!snapshot.exists || profile?.uid !== uid || profile?.phoneNumber !== phoneNumber || profile?.isActive !== true) {
    fail("permission-denied", "An active Admin profile is required.");
  }
  const isSuperAdmin = profile.role === "superAdmin";
  const assigned = Array.isArray(profile.authorizedCommunityIds) && profile.authorizedCommunityIds.includes(communityId);
  if (!isSuperAdmin && (profile.role !== "admin" || !assigned)) {
    fail("permission-denied", "You are not assigned to this community.");
  }
  const config = await db.collection("subscriptionConfiguration").doc("paymentMethods").get();
  if (!config.exists) return {communityId, upi: {enabled: false}, bank: {enabled: false}};
  const saved = config.data();
  return {
    communityId,
    upi: saved.upi?.enabled ? {enabled: true, vpa: saved.upi.vpa, payeeName: saved.upi.payeeName} : {enabled: false},
    bank: saved.bank?.enabled ? {
      enabled: true, accountHolderName: saved.bank.accountHolderName,
      bankName: saved.bank.bankName, accountNumber: saved.bank.accountNumber,
      ifsc: saved.bank.ifsc, branchName: saved.bank.branchName || "",
    } : {enabled: false},
    updatedAtMs: saved.updatedAt?.toMillis?.() ?? null,
  };
}

async function updateSubscriptionPaymentConfigCore({db, auth, data}) {
  const {uid, phoneNumber} = verifiedPhoneAuth(auth);
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      Object.keys(data).length !== 1 || !Object.hasOwn(data, "config") || typeof data.config !== "object") {
    fail("invalid-argument", "Invalid subscription payment configuration request.");
  }
  const config = validateConfig(data.config);
  const admin = await db.collection("admins").doc(uid).get();
  const profile = admin.data();
  if (!admin.exists || profile?.uid !== uid || profile?.phoneNumber !== phoneNumber ||
      profile?.role !== "superAdmin" || profile?.isActive !== true) {
    fail("permission-denied", "An active Super Admin is required.");
  }
  const ref = db.collection("subscriptionConfiguration").doc("paymentMethods");
  const eventRef = db.collection("subscriptionEvents").doc();
  await db.runTransaction(async tx => {
    const previous = await tx.get(ref);
    tx.set(ref, {...config, updatedAt: FieldValue.serverTimestamp(), updatedBy: uid});
    tx.create(eventRef, {
      type: "subscription_payment_methods_updated", schemaVersion: 2,
      actorUid: uid, actorRole: "superAdmin",
      previous: previous.exists ? previous.data() : null,
      current: config, createdAt: FieldValue.serverTimestamp(),
    });
  });
  return {saved: true};
}

module.exports = {validateConfig, getSubscriptionPaymentConfigCore, updateSubscriptionPaymentConfigCore};

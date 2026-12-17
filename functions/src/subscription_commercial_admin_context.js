"use strict";

const {RegistrationError, verifiedPhoneAuth} = require("./register_resident");
const {normalizeCommunityId} = require("./tenant_management");
const {commercialPaymentState, assignedPaymentSchedule} = require("./subscription_commercial_record");
const {paymentContract,pendingConversion}=require("./subscription_promotional_conversion");

async function getAdminCommercialSubscriptionPaymentContextCore({db, auth, data}) {
  const {uid, phoneNumber} = verifiedPhoneAuth(auth);
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      Object.keys(data).length !== 1 || typeof data.communityId !== "string") {
    throw new RegistrationError("invalid-argument", "A valid community ID is required.");
  }
  const communityId = normalizeCommunityId(data.communityId);
  if (!communityId || communityId !== data.communityId) {
    throw new RegistrationError("invalid-argument", "Invalid community ID.");
  }
  const adminSnap = await db.collection("admins").doc(uid).get();
  const admin = adminSnap.data();
  if (!adminSnap.exists || admin?.uid !== uid || admin?.phoneNumber !== phoneNumber ||
      admin?.role !== "admin" || admin?.isActive !== true ||
      !Array.isArray(admin.authorizedCommunityIds) || !admin.authorizedCommunityIds.includes(communityId)) {
    throw new RegistrationError("permission-denied", "An active Community Admin assigned to this community is required.");
  }
  const [subscriptionSnap, configSnap, communitySnap, submissionsSnap] = await Promise.all([
    db.collection("subscriptions").doc(communityId).get(),
    db.collection("subscriptionConfiguration").doc("paymentMethods").get(),
    db.collection("communities").doc(communityId).get(),
    db.collection("subscriptionPaymentSubmissions").where("communityId", "==", communityId).get(),
  ]);
  const root=subscriptionSnap.data();
  if (!subscriptionSnap.exists || root.schemaVersion !== 2) {
    throw new RegistrationError("failed-precondition", "A commercial subscription is required.");
  }
  const conversion=pendingConversion(root);
  const record=paymentContract(root);
  if (!record && root.planId==="promotional") return null;
  if (!record) throw new RegistrationError("failed-precondition","A paid commercial subscription is required.");
  let paymentSchedule;
  try { paymentSchedule = assignedPaymentSchedule(record); }
  catch (e) { throw new RegistrationError("failed-precondition", e.message); }
  const payment = commercialPaymentState(record);
  const obligations = payment.obligations.map(state => {
    const raw = record.obligations.find(item => item.installment === state.installment);
    return {...state, ...(conversion&&state.installment!==1?{overdue:false,paymentStatus:"scheduled_after_activation"}:{}), amountMinor: raw.amountMinor, verifiedPaidMinor: raw.verifiedPaidMinor ?? 0};
  });
  const config = configSnap.exists ? configSnap.data() : {};
  const community = communitySnap.data() || {};
  return {
    communityId, communityName: community.name || community.communityName || communityId,
    planId: record.planId, contractStartsAtMs: record.startsAtMs, contractEndsAtMs: record.endsAtMs,
    paymentSchedule, totalAmountMinor: record.price.totalMinor, obligations,
    ...(conversion?{conversionPending:true,payableInstallments:[1]}:{}),
    upi: config.upi?.enabled ? {enabled: true, vpa: config.upi.vpa, payeeName: config.upi.payeeName} : {enabled: false},
    bank: config.bank?.enabled ? {
      enabled: true, accountHolderName: config.bank.accountHolderName, bankName: config.bank.bankName,
      accountNumber: config.bank.accountNumber, ifsc: config.bank.ifsc, branchName: config.bank.branchName || "",
    } : {enabled: false},
    submissions: submissionsSnap.docs.map(doc => {
      const item = doc.data();
      return {submissionId: doc.id, installment: item.installment, amountMinor: item.amountMinor,
        paidAtMs: item.paidAtMs, method: item.method, reference: item.reference || null,
        status: item.status, proofStoragePath: item.proofStoragePath || null,
        receiptNumber: item.receipt?.receiptNumber || null};
    }).filter(item => item.status !== "rejected"),
  };
}
module.exports = {getAdminCommercialSubscriptionPaymentContextCore};

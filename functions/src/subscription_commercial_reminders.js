"use strict";

const {FieldValue, FieldPath} = require("firebase-admin/firestore");
const {createHash} = require("node:crypto");
const {RegistrationError, verifiedPhoneAuth} = require("./register_resident");
const {normalizeCommunityId} = require("./tenant_management");
const {resolvePaymentObligation} = require("./subscription_commercial_plans");
const {paymentContract,pendingConversion,activateScheduledConversionIfReady}=require("./subscription_promotional_conversion");
const {sendCanonicalNotification} = require("./notifications");

const fail = (code, message) => { throw new RegistrationError(code, message); };
const hash = value => createHash("sha256").update(value).digest("hex").slice(0, 48);
const DAY_MS = 86400000;

async function notifyCommunityAdmins({db, messaging, communityId, eventId, title, message}) {
  try {
    const admins = await db.collection("admins")
      .where("authorizedCommunityIds", "array-contains", communityId).get();
    const recipients = admins.docs.filter(d => d.data()?.uid === d.id &&
      d.data()?.role === "admin" && d.data()?.isActive === true).map(d => d.id);
    await Promise.all(recipients.map(async recipientUid => {
      const id = hash("commercial-subscription|" + eventId + "|" + recipientUid);
      const ref = db.collection("notifications").doc(id);
      try {
        const existing = await ref.get();
        if (existing.exists && ["sent", "partial", "no_devices"].includes(existing.data()?.deliveryStatus)) return;
        if (!existing.exists) await ref.create({
          communityId, recipientId: recipientUid, audience: "admin", role: "admin", appId: "admin",
          type: "payment", priority: "high", title, message, sourceEntityId: eventId,
          data: {route: "subscription"}, isRead: false, deliveryStatus: "pending",
          createdAt: FieldValue.serverTimestamp(),
        });
        const result = await sendCanonicalNotification({db, messaging, recipientUid, communityId,
          role: "admin", appId: "admin", notificationId: id, title, message,
          notificationData: {route: "subscription"}});
        await ref.update({deliveryStatus: result.noDevices ? "no_devices" :
          result.failureCount === 0 ? "sent" : result.successCount > 0 ? "partial" : "failed",
          successCount: result.successCount, failureCount: result.failureCount,
          updatedAt: FieldValue.serverTimestamp()});
      } catch (error) {
        console.error("Commercial subscription reminder notification failed.", {
          notificationId: id, code: error?.code || "unknown",
        });
      }
    }));
  } catch (error) {
    console.error("Commercial subscription reminder audience lookup failed.", {
      communityId, code: error?.code || "unknown",
    });
  }
}

async function extendCommercialSubscriptionDeadlineCore({db, auth, data, messaging, now = Date.now}) {
  const {uid, phoneNumber} = verifiedPhoneAuth(auth);
  if (!data || typeof data !== "object" || Array.isArray(data) ||
      Object.keys(data).some(k => !["communityId", "contractStartsAtMs", "installment", "extendedDueAtMs"].includes(k)) ||
      !["communityId", "contractStartsAtMs", "installment", "extendedDueAtMs"].every(k => Object.hasOwn(data, k))) {
    fail("invalid-argument", "Invalid subscription deadline extension.");
  }
  const communityId = normalizeCommunityId(data.communityId);
  if (!communityId || communityId !== data.communityId ||
      !Number.isSafeInteger(data.contractStartsAtMs) || data.contractStartsAtMs <= 0 ||
      ![1, 2].includes(data.installment) ||
      !Number.isSafeInteger(data.extendedDueAtMs) || data.extendedDueAtMs <= now()) {
    fail("invalid-argument", "Enter a valid community, contract, installment and future deadline.");
  }
  const ref = db.collection("subscriptions").doc(communityId);
  const eventRef = db.collection("subscriptionEvents").doc();
  const result = await db.runTransaction(async tx => {
    const [admin, snap] = await Promise.all([
      tx.get(db.collection("admins").doc(uid)), tx.get(ref),
    ]);
    const p = admin.data();
    if (!admin.exists || p?.uid !== uid || p?.phoneNumber !== phoneNumber || p?.role !== "superAdmin" || p?.isActive !== true) {
      fail("permission-denied", "An active Super Admin is required.");
    }
    const record = snap.data();
    if (!snap.exists || record?.schemaVersion !== 2 || record.startsAtMs !== data.contractStartsAtMs ||
        !Array.isArray(record.obligations)) fail("failed-precondition", "The specified commercial contract is not current.");
    const index = record.obligations.findIndex(o => o.installment === data.installment);
    if (index < 0) fail("not-found", "Installment not found.");
    const previous = record.obligations[index];
    const effectiveDueAtMs = previous.extendedDueAtMs ?? previous.originalDueAtMs;
    if (!Number.isSafeInteger(effectiveDueAtMs) || !Number.isSafeInteger(previous.originalDueAtMs)) {
      fail("failed-precondition", "The stored installment deadline is invalid.");
    }
    if (data.extendedDueAtMs === previous.extendedDueAtMs) {
      return {communityId, installment: data.installment, extendedDueAtMs: data.extendedDueAtMs, duplicate: true};
    }
    if (data.extendedDueAtMs <= effectiveDueAtMs) {
      fail("failed-precondition", "The new deadline must be later than the current effective deadline.");
    }
    const obligations = record.obligations.map((o, i) => i !== index ? o : ({
      ...o,
      extendedDueAtMs: data.extendedDueAtMs,
      reminderScheduleDueAtMs: data.extendedDueAtMs,
      sentReminderStages: [],
    }));
    tx.update(ref, {obligations, updatedAt: FieldValue.serverTimestamp(), updatedBy: uid});
    tx.create(eventRef, {
      communityId, subscriptionId: communityId, type: "commercial_payment_deadline_extended",
      schemaVersion: 2, actorUid: uid, actorRole: "superAdmin",
      contractStartsAtMs: data.contractStartsAtMs, installment: data.installment,
      previousDueAtMs: effectiveDueAtMs, extendedDueAtMs: data.extendedDueAtMs,
      createdAt: FieldValue.serverTimestamp(),
    });
    return {communityId, installment: data.installment, previousDueAtMs: effectiveDueAtMs,
      extendedDueAtMs: data.extendedDueAtMs, duplicate: false};
  });
  if (!result.duplicate && messaging) {
    await notifyCommunityAdmins({db, messaging, communityId,
      eventId: "deadline-extension|" + data.contractStartsAtMs + "|" + data.installment + "|" + data.extendedDueAtMs,
      title: "Subscription payment deadline extended",
      message: "The payment deadline for installment " + data.installment + " has been extended."});
  }
  return result;
}

async function runCommercialSubscriptionRemindersCore({db, messaging, now = Date.now, logger = console}) {
  const nowMs = now();
  const summary = {scanned: 0, reminders: 0, errors: 0};
  let cursor = null;
  while (true) {
    let query = db.collection("subscriptions").where("schemaVersion", "==", 2)
      .where("status", "==", "active").orderBy(FieldPath.documentId()).limit(100);
    if (cursor) query = query.startAfter(cursor);
    const page = await query.get();
    if (page.empty) break;
    for (const doc of page.docs) {
      summary.scanned++;
      const root = doc.data();
      const conversion=pendingConversion(root);
      if(conversion && nowMs>=conversion.effectiveAtMs) {
        try {if(await activateScheduledConversionIfReady({db,ref:doc.ref,nowMs}))continue;}
        catch(error){summary.errors++;logger.error?.("Promotional conversion activation failed",{communityId:doc.id,code:error?.code||"unknown"});continue;}
      }
      const record = paymentContract(root);
      if (!Array.isArray(record?.obligations)) continue;
      for (const obligation of record.obligations) {
        if(conversion&&obligation.installment!==1)continue;
        try {
          const dueAtMs = obligation.extendedDueAtMs ?? obligation.originalDueAtMs;
          if (!Number.isSafeInteger(dueAtMs) || !Number.isSafeInteger(obligation.amountMinor) ||
              !Number.isSafeInteger(obligation.verifiedPaidMinor ?? 0)) continue;
          const paid = obligation.verifiedPaidMinor ?? 0;
          if (paid >= obligation.amountMinor) continue;
          const stages = Array.isArray(obligation.sentReminderStages) ? obligation.sentReminderStages : [];
          const state = resolvePaymentObligation({...obligation, sentReminderStages:
            obligation.reminderScheduleDueAtMs === dueAtMs ? stages : []}, nowMs);
          if (!state.nextReminder) continue;
          const stage = state.nextReminder.stage;
          const eventId = hash(["commercial-subscription-reminder", doc.id, record.startsAtMs,
            obligation.installment, dueAtMs, stage].join("|"));
          const changed = await db.runTransaction(async tx => {
            const fresh = await tx.get(doc.ref);
            const freshRoot = fresh.data();
            const current = paymentContract(freshRoot);
            const freshConversion = pendingConversion(freshRoot);
            if (!fresh.exists || current?.schemaVersion !== 2 || current.startsAtMs !== record.startsAtMs ||
                Boolean(freshConversion)!==Boolean(conversion)) return false;
            const rows = current.obligations.map(o => {
              if (o.installment !== obligation.installment) return o;
              const currentDue = o.extendedDueAtMs ?? o.originalDueAtMs;
              const currentStages = o.reminderScheduleDueAtMs === currentDue ? (o.sentReminderStages || []) : [];
              if (currentDue !== dueAtMs || (o.verifiedPaidMinor ?? 0) >= o.amountMinor ||
                  currentStages.includes(stage)) return o;
              return {...o, reminderScheduleDueAtMs: currentDue,
                sentReminderStages: [...new Set([...currentStages, ...state.skippedReminderStages, stage])].sort()};
            });
            if (rows.every((o, i) => o === current.obligations[i])) return false;
            if(freshConversion)tx.update(doc.ref,{conversion:{...freshConversion,contract:{...current,obligations:rows}},updatedAt:FieldValue.serverTimestamp()});
            else tx.update(doc.ref, {obligations: rows, updatedAt: FieldValue.serverTimestamp()});
            tx.create(db.collection("subscriptionEvents").doc(eventId), {
              communityId: doc.id, subscriptionId: doc.id, type: "commercial_payment_reminder_sent",
              schemaVersion: 2, contractStartsAtMs: record.startsAtMs,
              installment: obligation.installment, dueAtMs, stage, createdAt: FieldValue.serverTimestamp(),
            });
            return true;
          });
          if (changed) {
            summary.reminders++;
            await notifyCommunityAdmins({db, messaging, communityId: doc.id, eventId,
              title: stage === 2 ? "Overdue subscription payment" : "Subscription payment reminder",
              message: stage === 2 ? "Installment " + obligation.installment + " is overdue and remains unpaid." :
                "Installment " + obligation.installment + " payment is approaching its due date."});
          }
        } catch (error) {
          summary.errors++;
          logger.error?.("Commercial subscription reminder failed.", {communityId: doc.id,
            installment: obligation.installment, code: error?.code || "unknown"});
        }
      }
    }
    cursor = page.docs[page.docs.length - 1];
    if (page.size < 100) break;
  }
  return summary;
}

module.exports = {extendCommercialSubscriptionDeadlineCore, runCommercialSubscriptionRemindersCore,notifyCommunityAdmins};

"use strict";

const {
  calculateCommercialPrice,
  resolveCommercialCapacity,
  validateCapacityOverrides,
  resolvePaymentObligation,
} = require("./subscription_commercial_plans");

// Calendar months in India local time, clamped at month end.
function addIndiaMonths(ms, months) {
  const offset = 19800000;
  const d = new Date(ms + offset);
  if (!Number.isFinite(d.getTime())) throw new TypeError("Invalid contract date.");
  const day = d.getUTCDate();
  d.setUTCDate(1);
  d.setUTCMonth(d.getUTCMonth() + months);
  const last = new Date(d.getTime());
  last.setUTCMonth(last.getUTCMonth() + 1, 0);
  d.setUTCDate(Math.min(day, last.getUTCDate()));
  return d.getTime() - offset;
}

// Internal builder only. The callable must authorize Super Admin and load
// central pricing in the same transaction as assignment.
function buildCommercialRecord(input, pricing) {
  const allowed = new Set(["planId", "startsAtMs", "capacityOverrides",
    "discountBps", "paymentSchedule"]);
  if (!input || typeof input !== "object" || Array.isArray(input) ||
      Object.keys(input).some((k) => !allowed.has(k))) {
    throw new TypeError("Unsupported commercial assignment input.");
  }
  const {planId, startsAtMs, capacityOverrides = {}, discountBps = 0,
    paymentSchedule} = input;
  if (!["promotional", "essential", "premium"].includes(planId) ||
      !Number.isSafeInteger(startsAtMs) || startsAtMs <= 0) {
    throw new TypeError("Invalid plan or contract start.");
  }
  const free = planId === "promotional";
  const annualPriceMinor = free ? 0 : pricing?.annualPricesMinor?.[planId];
  const schedule = paymentSchedule ?? (free ? "none" : "yearly");
  if (schedule === "half-yearly" &&
      !Number.isSafeInteger(pricing?.halfYearlySurchargeBps)) {
    throw new TypeError("Half-yearly pricing is not configured.");
  }
  const price = calculateCommercialPrice({
    planId, annualPriceMinor, discountBps, paymentSchedule: schedule,
    halfYearlySurchargeBps: pricing?.halfYearlySurchargeBps ?? 0,
  });
  const endsAtMs = free ? null : addIndiaMonths(startsAtMs, 12);
  const overrides = validateCapacityOverrides(capacityOverrides);
  const obligations = price.installmentsMinor.map((amountMinor, i) => ({
    installment: i + 1, amountMinor, verifiedPaidMinor: 0,
    originalDueAtMs: i === 0 ? startsAtMs : addIndiaMonths(startsAtMs, 6),
    extendedDueAtMs: null, sentReminderStages: [],
  }));
  return {
    schemaVersion: 2, planId, startsAtMs, endsAtMs,
    capacityOverrides: overrides,
    limits: resolveCommercialCapacity(planId, overrides),
    price, obligations,
  };
}

function commercialPaymentState(record, nowMs = Date.now()) {
  if (record?.schemaVersion !== 2 || !Array.isArray(record.obligations)) {
    throw new TypeError("Invalid commercial subscription record.");
  }
  const obligations = record.obligations.map((item) =>
    ({installment: item.installment, ...resolvePaymentObligation(item, nowMs)}));
  const overdue = obligations.some((item) => item.overdue);
  return {obligations, restrictNewBills: overdue,
    restrictNewPaidFacilityBookings: overdue};
}

// The frozen Super Admin contract is the only authority for payment schedule,
// scheduled amounts and installment identities. Never derive these from client input.
function assignedPaymentSchedule(record) {
  const price = record?.price;
  const schedule = price?.paymentSchedule;
  const count = record?.planId === "promotional" ? 0 :
    schedule === "yearly" ? 1 : schedule === "half-yearly" ? 2 : -1;
  if (count < 0 || (count === 0 && schedule !== "none") ||
      !Array.isArray(price?.installmentsMinor) || price.installmentsMinor.length !== count ||
      !Array.isArray(record.obligations) || record.obligations.length !== count ||
      !Number.isSafeInteger(price.totalMinor) || price.totalMinor < 0 ||
      !price.installmentsMinor.every(n => Number.isSafeInteger(n) && n >= 0) ||
      price.installmentsMinor.reduce((sum,n) => sum+n,0) !== price.totalMinor ||
      !price.installmentsMinor.every((amount,i) => record.obligations.filter(o =>
        o.installment === i+1 && o.amountMinor === amount).length === 1))
    throw new TypeError("Stored subscription payment schedule is inconsistent. Contact Hominode support.");
  return schedule;
}

module.exports = {buildCommercialRecord, commercialPaymentState, addIndiaMonths, assignedPaymentSchedule};

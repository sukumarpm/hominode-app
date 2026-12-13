"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const {buildCommercialPlans, resolveCommercialCapacity, calculateCommercialPrice,
  resolvePaymentObligation} = require("../src/subscription_commercial_plans");
const {buildCommercialRecord, commercialPaymentState, addIndiaMonths} =
  require("../src/subscription_commercial_record");

const start = Date.parse("2027-01-01T00:00:00+05:30");
const day = 86400000;
const pricing = {annualPricesMinor: {essential: 1200000, premium: 2400000},
  halfYearlySurchargeBps: 500};
const build = (extra = {}) => buildCommercialRecord({
  planId: "essential", startsAtMs: start, ...extra,
}, pricing);

test("promotional and essential share features and capacity; premium adds paid booking", () => {
  const plans = buildCommercialPlans({emergencySos: true});
  assert.deepEqual(plans.promotional.features, plans.essential.features);
  assert.deepEqual(plans.promotional.limits, plans.essential.limits);
  assert.equal(plans.essential.features.facilityBooking, true);
  assert.equal(plans.essential.features.paidFacilityBooking, false);
  assert.equal(plans.premium.features.paidFacilityBooking, true);
  assert.equal(plans.premium.features.emergencySos, true);
});

test("capacity overrides support 29 buildings and explicit unlimited", () => {
  const limits = resolveCommercialCapacity("essential", {maxBuildings: 29, maxUnits: 250, maxFacilities: null});
  assert.equal(limits.maxBuildings, 29);
  assert.equal(limits.maxUnits, 250);
  assert.equal(limits.maxFacilities, null);
  assert.equal(limits.maxAdminMobileDevices, 2);
  assert.throws(() => resolveCommercialCapacity("essential", {maxUnits: -1}));
  assert.throws(() => resolveCommercialCapacity("essential", {maxUnits: 1.5}));
  assert.throws(() => resolveCommercialCapacity("essential", {maxResidentMobileDevices: 1}));
});

test("default discount is zero; discount precedes half yearly surcharge", () => {
  assert.equal(build().price.discountBps, 0);
  const price = build({discountBps: 1000, paymentSchedule: "half-yearly"}).price;
  assert.equal(price.discountMinor, 120000);
  assert.equal(price.surchargeMinor, 54000);
  assert.equal(price.totalMinor, 1134000);
  assert.deepEqual(price.installmentsMinor, [567000, 567000]);
  const odd = calculateCommercialPrice({planId: "premium", annualPriceMinor: 101, paymentSchedule: "half-yearly"});
  assert.deepEqual(odd.installmentsMinor, [51, 50]);
  assert.throws(() => build({discountBps: 10001}));
});

test("commercial record freezes quoted pricing and uses calendar installments", () => {
  const record = build({paymentSchedule: "half-yearly"});
  assert.equal(record.endsAtMs, Date.parse("2028-01-01T00:00:00+05:30"));
  assert.equal(record.obligations[1].originalDueAtMs, Date.parse("2027-07-01T00:00:00+05:30"));
  assert.equal(addIndiaMonths(Date.parse("2027-08-31T00:00:00+05:30"), 6),
    Date.parse("2028-02-29T00:00:00+05:30"));
  assert.throws(() => build({annualPriceMinor: 1}));
  const promo = build({planId: "promotional"});
  assert.equal(promo.price.totalMinor, 0);
  assert.equal(promo.endsAtMs, null);
  assert.deepEqual(promo.obligations, []);
});

test("only overdue outstanding obligations trigger commercial restriction flags", () => {
  const record = build();
  assert.equal(commercialPaymentState(record, start - 1).restrictNewBills, false);
  assert.equal(commercialPaymentState(record, start).restrictNewBills, true);
  assert.equal(commercialPaymentState(record, start).restrictNewPaidFacilityBookings, true);
  const item = record.obligations[0];
  item.verifiedPaidMinor = item.amountMinor - 1;
  assert.equal(commercialPaymentState(record, start).restrictNewBills, true);
  item.extendedDueAtMs = start + 7 * day;
  assert.equal(commercialPaymentState(record, start).restrictNewBills, false);
  assert.equal(commercialPaymentState(record, start + 7 * day).restrictNewBills, true);
  item.verifiedPaidMinor = item.amountMinor;
  assert.equal(commercialPaymentState(record, start + 7 * day).restrictNewBills, false);
});

test("three reminder stages respect extension and previously sent stages", () => {
  const item = build().obligations[0];
  assert.equal(resolvePaymentObligation(item, start - 15 * day).nextReminder.stage, 0);
  item.sentReminderStages = [0];
  assert.equal(resolvePaymentObligation(item, start - 3 * day).nextReminder.stage, 1);
  item.extendedDueAtMs = start + 10 * day;
  assert.equal(resolvePaymentObligation(item, start).nextReminder, null);
  assert.equal(resolvePaymentObligation(item, start + 7 * day).nextReminder.stage, 1);
  item.sentReminderStages = [0, 1];
  assert.equal(resolvePaymentObligation(item, start + 13 * day).nextReminder.stage, 2);
  item.verifiedPaidMinor = item.amountMinor;
  assert.deepEqual(resolvePaymentObligation(item, start + 13 * day).reminderSchedule, []);
});

test("missed reminder stages do not trigger a burst of reminders", () => {
  const item = build().obligations[0];
  const state = resolvePaymentObligation(item, start + 4 * day);
  assert.equal(state.nextReminder.stage, 2);
  assert.deepEqual(state.skippedReminderStages, [0, 1]);
});

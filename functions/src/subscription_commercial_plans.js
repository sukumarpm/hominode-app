"use strict";

// Staged commercial defaults. Existing subscription resolution is unchanged.
const essentialLimits = Object.freeze({
  maxBuildings: null,
  maxUnits: 300,
  maxFacilities: 3,
  maxParkingSlots: 600,
  maxStaffVendors: 20,
  maxAdminMobileDevices: 2,
  maxSecurityMobileDevices: 2,
});
const premiumLimits = Object.freeze(Object.fromEntries(
  Object.keys(essentialLimits).map((key) => [key, null]),
));

function buildCommercialPlans(legacyEssentialFeatures) {
  const essential = Object.freeze({
    ...legacyEssentialFeatures,
    facilityBooking: true,
    communityMessaging: true,
    domesticStaff: true,
    manualVehicleLookup: true,
    parkingManagement: true,
    paidFacilityBooking: false,
    bulkParkingImport: false,
    automatedRecurringBilling: false,
    advancedVisitorPolicy: false,
    advancedFinancialReports: false,
    staffSalaryManagement: false,
  });
  const premium = Object.freeze({
    ...essential,
    paidFacilityBooking: true,
    events: true,
    bulkParkingImport: true,
    automatedRecurringBilling: true,
    advancedVisitorPolicy: true,
    advancedFinancialReports: true,
    advancedAuditReports: true,
    reportsCsv: true,
  });
  const plan = (id, name, features, limits) =>
    Object.freeze({id, name, features, limits});
  return Object.freeze({
    promotional: plan("promotional", "Hominode Promotional", essential, essentialLimits),
    essential: plan("essential", "Hominode Essential", essential, essentialLimits),
    premium: plan("premium", "Hominode Premium", premium, premiumLimits),
  });
}

// Null explicitly means unlimited; omitted keys inherit the plan default.
// Validate at the trusted Super Admin write boundary before persisting.
function validateCapacityOverrides(overrides = {}) {
  if (!overrides || typeof overrides !== "object" ||
      Array.isArray(overrides) ||
      ![Object.prototype, null].includes(Object.getPrototypeOf(overrides))) {
    throw new TypeError("Capacity overrides must be an object.");
  }
  const result = {};
  for (const [key, value] of Object.entries(overrides)) {
    if (!Object.prototype.hasOwnProperty.call(essentialLimits, key)) {
      throw new TypeError("Unsupported capacity parameter: " + key);
    }
    if (value !== null && (!Number.isSafeInteger(value) || value < 0)) {
      throw new TypeError(key + " must be a non-negative integer or null.");
    }
    result[key] = value;
  }
  return result;
}

function resolveCommercialCapacity(planId, overrides = {}) {
  if (!["promotional", "essential", "premium"].includes(planId)) {
    throw new TypeError("Unsupported commercial plan.");
  }
  return {
    ...(planId === "premium" ? premiumLimits : essentialLimits),
    ...validateCapacityOverrides(overrides),
  };
}

// Prices come from trusted central configuration, never client-supplied amounts.
// Rates are integer basis points (100 = 1%). Round half up to the nearest paise.
function calculateCommercialPrice({
  planId, annualPriceMinor, discountBps = 0, halfYearlySurchargeBps = 0,
  paymentSchedule,
}) {
  if (!["promotional", "essential", "premium"].includes(planId)) {
    throw new TypeError("Unsupported commercial plan.");
  }
  const promotional = planId === "promotional";
  const schedule = paymentSchedule ?? (promotional ? "none" : "yearly");
  const validRate = (rate) => Number.isSafeInteger(rate) && rate >= 0 && rate <= 10000;
  if (!validRate(discountBps) || !validRate(halfYearlySurchargeBps)) {
    throw new TypeError("Invalid subscription percentage.");
  }
  if (!Number.isSafeInteger(annualPriceMinor) || annualPriceMinor < 0 ||
      (promotional ? annualPriceMinor !== 0 : annualPriceMinor === 0)) {
    throw new TypeError("Invalid standard annual price.");
  }
  if (promotional ? schedule !== "none" || discountBps !== 0 :
      !["yearly", "half-yearly"].includes(schedule)) {
    throw new TypeError("Invalid subscription payment schedule or discount.");
  }
  const roundedRate = (amount, rate) =>
    Number((BigInt(amount) * BigInt(rate) + 5000n) / 10000n);
  const discountMinor = roundedRate(annualPriceMinor, discountBps);
  const discountedMinor = annualPriceMinor - discountMinor;
  const surchargeBps = schedule === "half-yearly" ? halfYearlySurchargeBps : 0;
  const surchargeMinor = roundedRate(discountedMinor, surchargeBps);
  const totalMinor = discountedMinor + surchargeMinor;
  if (!Number.isSafeInteger(totalMinor)) throw new TypeError("Subscription total exceeds supported range.");
  const firstMinor = schedule === "half-yearly" ? Math.ceil(totalMinor / 2) : totalMinor;
  return {
    planId, currency: "INR", annualPriceMinor, discountBps, discountMinor,
    discountedMinor, paymentSchedule: schedule, surchargeBps, surchargeMinor,
    totalMinor,
    installmentsMinor: promotional ? [] : schedule === "half-yearly" ?
      [firstMinor, totalMinor - firstMinor] : [totalMinor],
  };
}

module.exports = {
  calculateCommercialPrice,
  buildCommercialPlans,
  validateCapacityOverrides,
  resolveCommercialCapacity,
};

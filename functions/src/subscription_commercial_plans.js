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

module.exports = {
  buildCommercialPlans,
  validateCapacityOverrides,
  resolveCommercialCapacity,
};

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

module.exports = {buildCommercialPlans};

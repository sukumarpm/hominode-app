const { FieldValue, Timestamp } = require("firebase-admin/firestore");
const { RegistrationError } = require("./register_resident");
const { createHash } = require("node:crypto");
const { operationalAccessFailure, identityVerificationRequired } = require("./resident_identity");
const { resolveCommunitySubscriptionCore, subscriptionCanUseFeature } = require("./subscription_management");

const reservation = require('./facility_reservation');
const ACTIVE_BOOKING_STATUSES = new Set(["pending", "confirmed", "approved"]);
const BOOKING_TYPES = new Set(["daily", "weekly", "monthly", "yearly"]);
const MILLIS_PER_DAY = 24 * 60 * 60 * 1000;
const MAX_AVAILABILITY_DAYS = 62;

function clean(value) {
  return typeof value === "string" ? value.trim() : "";
}

function requireObject(data) {
  if (!data || typeof data !== "object" || Array.isArray(data)) {
    throw new RegistrationError("invalid-argument", "A request object is required.");
  }
  return data;
}

function requireAllowedKeys(data, allowed) {
  const unexpected = Object.keys(data).filter((key) => !allowed.has(key));
  if (unexpected.length > 0) {
    throw new RegistrationError(
      "invalid-argument",
      `Unexpected field: ${unexpected[0]}.`,
    );
  }
}

function requireDocumentId(value, label) {
  const id = clean(value);
  if (!id || id.length > 160 || id.includes("/")) {
    throw new RegistrationError("invalid-argument", `${label} is invalid.`);
  }
  return id;
}

function requireFiniteInteger(value, label, { min, max }) {
  const number = Number(value);
  if (!Number.isInteger(number) || number < min || number > max) {
    throw new RegistrationError(
      "invalid-argument",
      `${label} must be between ${min} and ${max}.`,
    );
  }
  return number;
}

function requireTimezoneOffset(value) {
  return requireFiniteInteger(value, "timezoneOffsetMinutes", {
    min: -14 * 60,
    max: 14 * 60,
  });
}

function requireMillis(value, label) {
  const number = Number(value);
  if (!Number.isSafeInteger(number) || number <= 0 || number > 253402214400000) {
    throw new RegistrationError("invalid-argument", `${label} is invalid.`);
  }
  return number;
}

function requireTimeSlot(value) {
  const slot = clean(value);
  if (!slot || slot.length > 120) {
    throw new RegistrationError("invalid-argument", "A valid time slot is required.");
  }
  return slot;
}

function canonicalResidentType(profile) {
  function canonical(value) {
    const text = clean(value).toLowerCase();
    return text === "owner" || text === "tenant" ? text : null;
  }

  const rawResidentType = profile?.residentType;
  const rawOwnershipType = profile?.ownershipType;
  const residentType = rawResidentType == null ? null : canonical(rawResidentType);
  const ownershipType = rawOwnershipType == null ? null : canonical(rawOwnershipType);

  if (rawResidentType != null && residentType == null) return null;
  if (rawOwnershipType != null && ownershipType == null) return null;
  if (residentType && ownershipType && residentType !== ownershipType) return null;
  return residentType || ownershipType;
}

function requireResidentProfile(snapshot, auth) {
  if (!auth?.uid) throw new RegistrationError("unauthenticated", "Sign in to continue.");
  const profile = snapshot.data() || {};
  if (!snapshot.exists || profile.uid !== auth.uid || profile.role !== "resident" ||
      !clean(profile.communityId) || profile.communityId.includes("/")) {
    throw new RegistrationError("permission-denied", "Resident access is unavailable.");
  }
  return {...profile, residentType: canonicalResidentType(profile)};
}

async function requireOperationalResident(db, auth, transaction = null) {
  if (!auth?.uid) throw new RegistrationError("unauthenticated", "Sign in to continue.");
  const read = ref => transaction ? transaction.get(ref) : ref.get();
  const resident = requireResidentProfile(await read(db.collection("users").doc(auth.uid)), auth);
  const communitySnapshot = await read(db.collection("communities").doc(resident.communityId));
  const community = {...(communitySnapshot.data() || {}), id: resident.communityId};
  // Use the central resident policy, with the explicit verification state also
  // required by operational Firestore rules (no legacy inference from a boolean).
  if (!communitySnapshot.exists || !resident.residentType ||
      operationalAccessFailure(resident, community) ||
      (Object.hasOwn(resident, "status") && resident.status !== "active") ||
      (identityVerificationRequired(resident.residentType, community) &&
        resident.identityVerificationStatus !== "verified")) {
    throw new RegistrationError("permission-denied", "Your resident account or community is not eligible for facility booking.");
  }
  return {resident, community};
}

// No timezone is inferred from the caller, server locale, or geographic guesses.
// Communities must have a trusted IANA timeZone configured before booking.
function requireCommunityTimeZone(community) {
  const timeZone = clean(community.timeZone);
  try {
    if (!timeZone) throw new Error("missing");
    return new Intl.DateTimeFormat("en", {timeZone}).resolvedOptions().timeZone;
  } catch (_) {
    throw new RegistrationError("failed-precondition", "The community booking time zone is not configured correctly.");
  }
}

function requireAmenityData(snapshot, resident) {
  if (!snapshot.exists) {
    throw new RegistrationError("not-found", "This facility no longer exists.");
  }

  const amenity = snapshot.data() || {};
  if (
    clean(amenity.communityId) !== resident.communityId ||
    amenity.isAvailable !== true
  ) {
    throw new RegistrationError(
      "failed-precondition",
      "This facility is not available for booking.",
    );
  }

  const slots = Array.isArray(amenity.timeSlots)
    ? amenity.timeSlots
        .filter((value) => typeof value === "string")
        .map((value) => value.trim())
        .filter(Boolean)
    : [];

  if (slots.length === 0) {
    throw new RegistrationError(
      "failed-precondition",
      "This facility has no bookable time slots.",
    );
  }

  const allowMultipleBookings = amenity.allowMultipleBookings === true;
  const rawCapacity = Number(amenity.maxCapacity);
  const maxCapacity =
    Number.isInteger(rawCapacity) && rawCapacity > 0 ? rawCapacity : 1;

  if (allowMultipleBookings && !(Number.isInteger(rawCapacity) && rawCapacity > 0)) {
    throw new RegistrationError(
      "failed-precondition",
      "This facility has an invalid booking capacity.",
    );
  }

  return {
    ...amenity,
    timeSlots: slots,
    allowMultipleBookings,
    maxCapacity,
  };
}

async function requireAmenity(db, amenityId, resident) {
  const snapshot = await db.collection("amenities").doc(amenityId).get();
  return requireAmenityData(snapshot, resident);
}

function localDateKeyFromMillis(value, timeZone) {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone, year: "numeric", month: "2-digit", day: "2-digit",
  }).formatToParts(new Date(value));
  const part = type => parts.find(item => item.type === type).value;
  return `${part("year")}-${part("month")}-${part("day")}`;
}

// Interpret the resident-selected civil date in the phone's offset, not the
// community's timezone. The resulting day is then booked in community time.
// Old clients without an offset retain their original community-time behavior.
function requestedDateKey(value, timeZone, timezoneOffsetMinutes = null) {
  if (timezoneOffsetMinutes == null) {
    return localDateKeyFromMillis(value, timeZone);
  }
  const shifted = new Date(value + timezoneOffsetMinutes * 60 * 1000);
  if (!Number.isFinite(shifted.getTime())) {
    throw new RegistrationError('invalid-argument', 'Booking date is invalid.');
  }
  return shifted.toISOString().slice(0, 10);
}

function nextDateKey(key) {
  return new Date(Date.parse(`${key}T00:00:00Z`) + MILLIS_PER_DAY).toISOString().slice(0, 10);
}

function startOfLocalDay(key, timeZone) {
  // Locate the first instant of the local date. This handles 23/25-hour days
  // and zones whose DST transition occurs at midnight, without a fixed offset.
  const nominal = Date.parse(`${key}T00:00:00Z`);
  let low = nominal - 2 * MILLIS_PER_DAY;
  let high = nominal + 2 * MILLIS_PER_DAY;
  while (low < high) {
    const middle = Math.floor((low + high) / 2);
    if (localDateKeyFromMillis(middle, timeZone) < key) low = middle + 1;
    else high = middle;
  }
  return low;
}

function dayBounds(value, timeZone, timezoneOffsetMinutes = null) {
  const key = requestedDateKey(value, timeZone, timezoneOffsetMinutes);
  return {key, startMs: startOfLocalDay(key, timeZone),
    endMs: startOfLocalDay(nextDateKey(key), timeZone) - 1};
}

function enumerateDays(startDateMs, endDateMs, timeZone, timezoneOffsetMinutes = null) {
  const first = requestedDateKey(startDateMs, timeZone, timezoneOffsetMinutes);
  let last;
  if (timezoneOffsetMinutes == null) {
    last = localDateKeyFromMillis(endDateMs, timeZone);
  } else {
    // The mobile app sends device-local midnights. Across device DST changes,
    // the UTC interval may be 23 or 25 hours; round to civil calendar days.
    // This preserves the correct last date without knowing the device IANA zone.
    if (endDateMs < startDateMs) {
      throw new RegistrationError('invalid-argument', 'The availability date range is invalid.');
    }
    const calendarDays = Math.round((endDateMs - startDateMs) / MILLIS_PER_DAY);
    if (calendarDays >= MAX_AVAILABILITY_DAYS) {
      throw new RegistrationError('invalid-argument',
        `Availability can be checked for at most ${MAX_AVAILABILITY_DAYS} days at a time.`);
    }
    last = first;
    for (let index = 0; index < calendarDays; index++) last = nextDateKey(last);
  }
  if (last < first) throw new RegistrationError("invalid-argument", "The availability date range is invalid.");
  const days = [];
  for (let key = first; key <= last; key = nextDateKey(key)) {
    if (days.length >= MAX_AVAILABILITY_DAYS) {
      throw new RegistrationError("invalid-argument", `Availability can be checked for at most ${MAX_AVAILABILITY_DAYS} days at a time.`);
    }
    const startMs = startOfLocalDay(key, timeZone);
    const endMs = startOfLocalDay(nextDateKey(key), timeZone) - 1;
    if (startMs <= endMs) days.push({key, startMs, endMs});
  }
  return days;
}

function bookingDayKey(communityId, amenityId, dateKey) {
  return createHash("sha256").update(JSON.stringify([communityId, amenityId, dateKey])).digest("hex");
}

function bookingSlotKey(dayKey, timeSlot) {
  return createHash("sha256").update(JSON.stringify([dayKey, timeSlot])).digest("hex");
}

function activeBookingsFromSnapshot(snapshot, resident, amenityId, nowMs) {
  return snapshot.docs
    .map((doc) => ({ id: doc.id, ...(doc.data() || {}) }))
    .filter((booking) => {
      return (
        clean(booking.communityId) === resident.communityId &&
        clean(booking.amenityId) === amenityId &&
        ACTIVE_BOOKING_STATUSES.has(clean(booking.status).toLowerCase()) &&
        !reservation.expired(booking, nowMs)
      );
    });
}

function positivePeople(value) {
  const people = Number(value);
  return Number.isInteger(people) && people > 0 ? people : 1;
}

function availabilityForSlot(amenity, bookings, timeSlot, numberOfPeople) {
  const matching = bookings.filter((booking) => clean(booking.timeSlot) === timeSlot);
  const totalPeople = matching.reduce(
    (sum, booking) => sum + positivePeople(booking.numberOfPeople),
    0,
  );

  if (!amenity.allowMultipleBookings) {
    const available = matching.length === 0;
    return {
      available,
      reason: available ? "Available" : "Already booked",
      remainingSpots: available ? 1 : 0,
      totalCapacity: 1,
      bookingCount: matching.length,
      totalPersonsBooked: totalPeople,
    };
  }

  const remainingSpots = Math.max(0, amenity.maxCapacity - totalPeople);
  const available = remainingSpots >= numberOfPeople;
  return {
    available,
    reason: available ? "Available" : "Not enough capacity",
    remainingSpots,
    totalCapacity: amenity.maxCapacity,
    bookingCount: matching.length,
    totalPersonsBooked: totalPeople,
  };
}

function buildAvailability({
  amenity,
  bookings,
  days,
  timeZone,
  numberOfPeople,
}) {
  const grouped = new Map();

  for (const booking of bookings) {
    const timestamp = booking.date;
    if (!timestamp || typeof timestamp.toMillis !== "function") continue;
    const millis = timestamp.toMillis();
    const key = booking.bookingDateKey || localDateKeyFromMillis(millis, timeZone);
    if (!grouped.has(key)) grouped.set(key, []);
    grouped.get(key).push(booking);
  }

  const dates = {};
  for (const day of days) {
    const dayBookings = grouped.get(day.key) || [];
    const slots = {};
    let fullyBooked = true;

    for (const timeSlot of amenity.timeSlots) {
      const result = availabilityForSlot(
        amenity,
        dayBookings,
        timeSlot,
        numberOfPeople,
      );
      slots[timeSlot] = result;
      if (result.available) fullyBooked = false;
    }

    dates[day.key] = { fullyBooked, slots };
  }

  return dates;
}

function numberPrice(value) {
  const number = Number(value);
  return Number.isFinite(number) && number >= 0 ? number : null;
}

function effectiveDailyPrice(amenity, resident) {
  const isFree = amenity.isFree === true;
  const explicitMode = clean(amenity.pricingMode).toLowerCase();
  const pricingMode = explicitMode || (isFree ? "free" : "flat");

  if (pricingMode === "free") {
    if (!isFree) {
      throw new RegistrationError(
        "failed-precondition",
        "This facility has invalid pricing.",
      );
    }
    return 0;
  }

  if (pricingMode === "flat") {
    const value = numberPrice(amenity.pricePerDay);
    if (isFree || value == null) {
      throw new RegistrationError(
        "failed-precondition",
        "This facility price is unavailable.",
      );
    }
    return value;
  }

  if (pricingMode === "resident_type") {
    if (isFree || numberPrice(amenity.pricePerDay) !== 0 || !resident.residentType) {
      throw new RegistrationError(
        "failed-precondition",
        "Your owner or tenant facility price is unavailable.",
      );
    }

    const value =
      resident.residentType === "owner"
        ? numberPrice(amenity.ownerPricePerDay)
        : numberPrice(amenity.tenantPricePerDay);

    if (value == null) {
      throw new RegistrationError(
        "failed-precondition",
        "Your owner or tenant facility price is unavailable.",
      );
    }
    return value;
  }

  throw new RegistrationError(
    "failed-precondition",
    "This facility has an unsupported pricing mode.",
  );
}

function packagePrice(amenity, bookingType, dailyPrice) {
  if (bookingType === "daily") return dailyPrice;

  const packageKey =
    bookingType === "weekly"
      ? "Weekly"
      : bookingType === "monthly"
        ? "Monthly"
        : "Yearly";

  const packages =
    amenity.subscriptionPackages &&
    typeof amenity.subscriptionPackages === "object" &&
    !Array.isArray(amenity.subscriptionPackages)
      ? amenity.subscriptionPackages
      : null;

  const value = packages ? numberPrice(packages[packageKey]) : null;
  if (amenity.hasSubscriptionPackages !== true || value == null) {
    throw new RegistrationError(
      "failed-precondition",
      `${packageKey} booking is not configured for this facility.`,
    );
  }
  return value;
}

function packageDates(dateMs, bookingType) {
  const durationDays =
    bookingType === "weekly"
      ? 7
      : bookingType === "monthly"
        ? 30
        : bookingType === "yearly"
          ? 365
          : 1;

  return {
    packageType:
      bookingType === "daily"
        ? null
        : bookingType[0].toUpperCase() + bookingType.slice(1),
    validityDays: durationDays,
    subscriptionStartMs: dateMs,
    subscriptionEndMs:
      bookingType === "daily"
        ? dateMs
        : dateMs + durationDays * MILLIS_PER_DAY,
  };
}

function validateFamilyMembers(value) {
  if (value == null) return [];
  if (!Array.isArray(value) || value.length > 20) {
    throw new RegistrationError(
      "invalid-argument",
      "Family members must be a short list.",
    );
  }
  return value.map((item) => {
    const name = clean(item);
    if (!name || name.length > 120) {
      throw new RegistrationError(
        "invalid-argument",
        "A family member name is invalid.",
      );
    }
    return name;
  });
}

function todayKey(timeZone) {
  return localDateKeyFromMillis(Date.now(), timeZone);
}

function validateCreateInput(data) {
  const input = requireObject(data);
  requireAllowedKeys(
    input,
    new Set([
      "amenityId",
      "dateMs",
      "timeSlot",
      "bookingType",
      "numberOfPeople",
      "familyMembers",
      "timezoneOffsetMinutes",
    ]),
  );

  const timezoneOffsetMinutes = input.timezoneOffsetMinutes == null
    ? null : requireTimezoneOffset(input.timezoneOffsetMinutes);
  const amenityId = requireDocumentId(input.amenityId, "Amenity");
  const dateMs = requireMillis(input.dateMs, "dateMs");
  const timeSlot = requireTimeSlot(input.timeSlot);
  const bookingType = clean(input.bookingType || "daily").toLowerCase();
  if (!BOOKING_TYPES.has(bookingType)) {
    throw new RegistrationError("invalid-argument", "Booking type is invalid.");
  }

  return {
    amenityId,
    dateMs,
    timeSlot,
    bookingType,
    numberOfPeople: requireFiniteInteger(input.numberOfPeople ?? 1, "numberOfPeople", {
      min: 1,
      max: 1000,
    }),
    familyMembers: validateFamilyMembers(input.familyMembers),
    timezoneOffsetMinutes,
  };
}

function validateAvailabilityInput(data) {
  const input = requireObject(data);
  requireAllowedKeys(
    input,
    new Set([
      "amenityId",
      "startDateMs",
      "endDateMs",
      "numberOfPeople",
      "timezoneOffsetMinutes",
    ]),
  );

  const timezoneOffsetMinutes = input.timezoneOffsetMinutes == null
    ? null : requireTimezoneOffset(input.timezoneOffsetMinutes);
  return {
    amenityId: requireDocumentId(input.amenityId, "Amenity"),
    startDateMs: requireMillis(input.startDateMs, "startDateMs"),
    endDateMs: requireMillis(input.endDateMs, "endDateMs"),
    timezoneOffsetMinutes,
    numberOfPeople: requireFiniteInteger(input.numberOfPeople ?? 1, "numberOfPeople", {
      min: 1,
      max: 1000,
    }),
  };
}

async function bookingQuery(db, amenityId, startMs, endMs, transaction = null) {
  const query = db
    .collection("bookings")
    .where("amenityId", "==", amenityId)
    .where("date", ">=", Timestamp.fromMillis(startMs))
    .where("date", "<=", Timestamp.fromMillis(endMs));

  return transaction ? transaction.get(query) : query.get();
}

async function scopedBookingQuery(db, resident, amenityId, days, timeZone, transaction = null, nowMs = Date.now()) {
  const read = query => transaction ? transaction.get(query) : query.get();
  const snapshots = [await bookingQuery(db, amenityId, days[0].startMs, days[days.length - 1].endMs, transaction)];
  // Single-field index, no additional composite index or migration required.
  for (let offset = 0; offset < days.length; offset += 30) {
    const keys = days.slice(offset, offset + 30).map(day => bookingDayKey(resident.communityId, amenityId, day.key));
    snapshots.push(await read(db.collection("bookings").where("bookingDayKey", "in", keys)));
  }
  const byId = new Map();
  const keys = new Set(days.map(day => day.key));
  for (const snapshot of snapshots) for (const booking of activeBookingsFromSnapshot(snapshot, resident, amenityId, nowMs)) {
    const key = booking.bookingDateKey || (booking.date?.toMillis && localDateKeyFromMillis(booking.date.toMillis(), timeZone));
    if (keys.has(key)) byId.set(booking.id, booking);
  }
  return [...byId.values()];
}

async function getAmenityAvailabilityCore({ db, auth, data, now = Date.now }) {
  const input = validateAvailabilityInput(data);
  const {resident, community} = await requireOperationalResident(db, auth);
  const timeZone = requireCommunityTimeZone(community);
  const amenity = await requireAmenity(db, input.amenityId, resident);
  const days = enumerateDays(
    input.startDateMs,
    input.endDateMs,
    timeZone,
    input.timezoneOffsetMinutes,
  );

  if (input.numberOfPeople > amenity.maxCapacity && amenity.allowMultipleBookings) {
    return {
      amenityId: input.amenityId,
      maxCapacity: amenity.maxCapacity,
      allowMultipleBookings: amenity.allowMultipleBookings,
      dates: Object.fromEntries(
        days.map((day) => [
          day.key,
          {
            fullyBooked: true,
            slots: Object.fromEntries(
              amenity.timeSlots.map((slot) => [
                slot,
                {
                  available: false,
                  reason: "Requested group exceeds facility capacity",
                  remainingSpots: 0,
                  totalCapacity: amenity.maxCapacity,
                  bookingCount: 0,
                  totalPersonsBooked: 0,
                },
              ]),
            ),
          },
        ]),
      ),
    };
  }

  const bookings = await scopedBookingQuery(db, resident, input.amenityId, days, timeZone, null, reservation.trustedNow(now));

  return {
    amenityId: input.amenityId,
    maxCapacity: amenity.allowMultipleBookings ? amenity.maxCapacity : 1,
    allowMultipleBookings: amenity.allowMultipleBookings,
    dates: buildAvailability({
      amenity,
      bookings,
      days,
      timeZone,
      numberOfPeople: input.numberOfPeople,
    }),
  };
}

async function createAmenityBookingCore({ db, auth, data, now = Date.now }) {
  if (!auth?.uid) {
    throw new RegistrationError("unauthenticated", "Sign in to continue.");
  }

  const input = validateCreateInput(data);
  const bookingRef = db.collection("bookings").doc();

  return db.runTransaction(async (transaction) => {
    const nowMs = reservation.trustedNow(now);
    const {resident, community} = await requireOperationalResident(db, auth, transaction);
    const entitlement = await resolveCommunitySubscriptionCore({db, communityId: resident.communityId, transaction});
    if (entitlement?.communityId !== resident.communityId ||
        !subscriptionCanUseFeature(entitlement, "facilityBooking", nowMs)) {
      throw new RegistrationError("permission-denied", "Your community subscription does not allow new facility bookings.");
    }
    const timeZone = requireCommunityTimeZone(community);

    const amenityRef = db.collection("amenities").doc(input.amenityId);
    const amenitySnapshot = await transaction.get(amenityRef);
    const amenity = requireAmenityData(amenitySnapshot, resident);

    if (!amenity.timeSlots.includes(input.timeSlot)) {
      throw new RegistrationError(
        "failed-precondition",
        "This time slot is no longer available for the facility.",
      );
    }

    if (input.numberOfPeople > amenity.maxCapacity) {
      throw new RegistrationError(
        "failed-precondition",
        "The requested group exceeds this facility's capacity.",
      );
    }

    const selectedDay = dayBounds(input.dateMs, timeZone, input.timezoneOffsetMinutes);
    if (selectedDay.key < localDateKeyFromMillis(nowMs, timeZone)) {
      throw new RegistrationError(
        "failed-precondition",
        "Past dates cannot be booked.",
      );
    }

    const dayKey = bookingDayKey(resident.communityId, input.amenityId, selectedDay.key);
    const slotKey = bookingSlotKey(dayKey, input.timeSlot);
    // An explicit shared write serializes contenders, including empty buckets.
    // Counts remain derived from bookings, so existing Admin cancellations work.
    const slotRef = db.collection("amenityBookingSlots").doc(slotKey);
    await transaction.get(slotRef);
    const bookings = await scopedBookingQuery(db, resident, input.amenityId, [selectedDay], timeZone, transaction, nowMs);
    const availability = availabilityForSlot(
      amenity,
      bookings,
      input.timeSlot,
      input.numberOfPeople,
    );

    if (!availability.available) {
      throw new RegistrationError(
        "failed-precondition",
        availability.reason === "Not enough capacity"
          ? "There is not enough remaining capacity for this time slot."
          : "This time slot has already been booked.",
      );
    }

    const dailyPrice = effectiveDailyPrice(amenity, resident);
    const price = packagePrice(amenity, input.bookingType, dailyPrice);
    const priceMinor = Math.round(price * 100);
    if (!Number.isSafeInteger(priceMinor) || Math.abs(price * 100 - priceMinor) > 0.000001) {
      throw new RegistrationError('failed-precondition', 'Facility price must be an exact supported INR amount.');
    }
    const paid = priceMinor > 0;
    // Use the authoritative resident-specific price, not a client price.
    // Legacy subscriptions retain their existing facility access.
    if (paid && entitlement.schemaVersion === 2 &&
        !subscriptionCanUseFeature(entitlement, "paidFacilityBooking", nowMs)) {
      throw new RegistrationError("failed-precondition",
        "New paid facility bookings are temporarily unavailable for your community. Please contact your Community Admin.");
    }
    const startMs = paid ? reservation.bookingStart(selectedDay.key, input.timeSlot, timeZone) : null;
    if (paid && startMs <= nowMs) throw new RegistrationError('failed-precondition', 'This facility slot has already started.');
    const expiryMs = paid ? Math.min(nowMs + 3 * 60 * 60 * 1000, startMs) : null;
    const packageData = packageDates(selectedDay.startMs, input.bookingType);

    const flatId = clean(resident.flatId);
    const buildingId = clean(resident.buildingId);
    if (!flatId || !buildingId) {
      throw new RegistrationError(
        "failed-precondition",
        "Your resident unit assignment is incomplete.",
      );
    }

    const bookingData = {
      userId: auth.uid,
      userName: clean(resident.name) || clean(resident.fullName) || "Resident",
      userEmail: clean(resident.email),
      flatId,
      flatLabel: clean(resident.flatLabel) || flatId,
      buildingId,
      organizationId: clean(resident.organizationId) || null,
      communityId: resident.communityId,

      amenityId: input.amenityId,
      amenityName: clean(amenity.name) || "Amenity",

      bookingType: input.bookingType,
      packageType: packageData.packageType,

      date: Timestamp.fromMillis(selectedDay.startMs),
      bookingDateKey: selectedDay.key,
      bookingDayKey: dayKey,
      bookingSlotKey: slotKey,
      bookingTimeZone: timeZone,
      timeSlot: input.timeSlot,

      subscriptionStartDate: Timestamp.fromMillis(
        packageData.subscriptionStartMs,
      ),
      subscriptionEndDate: Timestamp.fromMillis(
        packageData.subscriptionEndMs,
      ),
      validityDays: packageData.validityDays,

      numberOfPeople: input.numberOfPeople,

      price,
      pricePerDay: dailyPrice,

      facilityFinancialVersion: 1,
      amountMinor: priceMinor,
      currency: 'INR',
      status: paid ? 'pending' : 'confirmed',
      paymentStatus: paid ? 'awaiting_payment' : 'not_required',
      ...(paid ? {bookingStartAt: Timestamp.fromMillis(startMs),
        reservationExpiresAt: Timestamp.fromMillis(expiryMs)} : {}),
      cancellationDate: null,
      cancellationReason: null,

      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    };

    if (input.familyMembers.length > 0) {
      bookingData.familyMembers = input.familyMembers;
    }

    const adminId = clean(amenity.adminId);
    const adminName = clean(amenity.adminName);
    const adminEmail = clean(amenity.adminEmail);
    if (adminId) {
      bookingData.adminId = adminId;
      if (adminName) bookingData.adminName = adminName;
      if (adminEmail) bookingData.adminEmail = adminEmail;
    }

    transaction.set(slotRef, {communityId: resident.communityId, amenityId: input.amenityId,
      bookingDateKey: selectedDay.key, timeSlot: input.timeSlot, updatedAt: FieldValue.serverTimestamp()});
    transaction.create(bookingRef, bookingData);

    return {
      bookingId: bookingRef.id,
      status: bookingData.status,
      paymentStatus: bookingData.paymentStatus,
      amountMinor: priceMinor,
      reservationExpiresAtMs: expiryMs,
      price,
      pricePerDay: dailyPrice,
      remainingSpotsAfterBooking: amenity.allowMultipleBookings
        ? Math.max(0, availability.remainingSpots - input.numberOfPeople)
        : 0,
    };
  });
}

function validateCancelInput(data) {
  const input = requireObject(data);
  requireAllowedKeys(input, new Set(["bookingId", "reason"]));

  const reason = input.reason == null ? "" : clean(input.reason);
  if (reason.length > 500) {
    throw new RegistrationError(
      "invalid-argument",
      "Cancellation reason is too long.",
    );
  }

  return {
    bookingId: requireDocumentId(input.bookingId, "Booking"),
    reason,
  };
}

async function cancelAmenityBookingCore({ db, auth, data, now = Date.now }) {
  if (!auth?.uid) {
    throw new RegistrationError("unauthenticated", "Sign in to continue.");
  }

  const input = validateCancelInput(data);
  const bookingRef = db.collection("bookings").doc(input.bookingId);

  return db.runTransaction(async (transaction) => {
    const residentRef = db.collection("users").doc(auth.uid);
    const residentSnapshot = await transaction.get(residentRef);
    // Cancellation is an exit operation: an authenticated canonical resident
    // may cancel their own current-community booking despite downgrade, expiry,
    // lost identity eligibility, or resident/community inactivity. No new access
    // is granted to another owner's or another community's booking.
    const resident = requireResidentProfile(residentSnapshot, auth);

    const bookingSnapshot = await transaction.get(bookingRef);
    if (!bookingSnapshot.exists) {
      throw new RegistrationError("not-found", "Booking was not found.");
    }

    const booking = bookingSnapshot.data() || {};
    if (
      clean(booking.userId) !== auth.uid ||
      clean(booking.communityId) !== resident.communityId
    ) {
      throw new RegistrationError(
        "permission-denied",
        "You cannot cancel this booking.",
      );
    }

    if(!input.reason?.trim())throw new RegistrationError('invalid-argument','A cancellation reason is required.');
    const status = clean(booking.status).toLowerCase();
    if (status === "cancelled" || status === "canceled" || (reservation.managed(booking) && status === "expired")) {
      return { bookingId: input.bookingId, status: status === "expired" ? "expired" : "cancelled", idempotent: true };
    }
    if (!ACTIVE_BOOKING_STATUSES.has(status)) {
      throw new RegistrationError(
        "failed-precondition",
        "This booking can no longer be cancelled.",
      );
    }

    const nowMs = reservation.trustedNow(now);
    const timedOut = reservation.expired(booking, nowMs);
    if (!timedOut) {
      const community = (await transaction.get(db.collection('communities').doc(booking.communityId))).data();
      reservation.requireUpcoming(booking, booking.bookingTimeZone || requireCommunityTimeZone(community || {}), reservation.trustedNow(now));
    }
    if (booking.cancellationStatus === 'requested') return {bookingId:input.bookingId,status:booking.status,cancellationStatus:'requested',idempotent:true};
    // An expired reported hold has no reservation left to cancel. Keep its
    // report available for late receipt reconciliation, not a new request.
    if (timedOut && (booking.paymentStatus === 'payment_reported' || booking.paymentReport)) {
      transaction.update(bookingRef,{status:'expired',updatedAt:FieldValue.serverTimestamp()});
      return {bookingId:input.bookingId,status:'expired',idempotent:false};
    }
    if (booking.paymentStatus === 'paid' || booking.paymentStatus === 'payment_reported' || booking.paymentReport) {
      if (!input.reason?.trim()) throw new RegistrationError('invalid-argument','A cancellation reason is required.');
      transaction.create(db.collection('auditLogs').doc(`facility_cancel_request_${input.bookingId}`),require('./audit_log').buildAuditLog({actorUid:auth.uid,actorRole:'resident',communityId:booking.communityId,action:'facility.booking.cancellation_request',targetType:'booking',targetId:input.bookingId,summary:'Resident requested Admin cancellation',metadata:{reason:input.reason.trim()}}));
      transaction.update(bookingRef,{cancellationStatus:'requested',cancellationReason:input.reason.trim(),cancellationRequestedAt:FieldValue.serverTimestamp(),updatedAt:FieldValue.serverTimestamp()});
      return {bookingId:input.bookingId,status:booking.status,cancellationStatus:'requested',idempotent:false};
    }
    const nextStatus = timedOut ? 'expired' : 'cancelled';
    const update = {
      status: nextStatus,
      ...(reservation.managed(booking) && booking.paymentStatus === 'awaiting_payment'
        ? {paymentStatus: timedOut ? 'expired' : 'cancelled'} : {}),
      cancellationDate: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    };
    if (input.reason) update.cancellationReason = input.reason;

    transaction.update(bookingRef, update);

    return {
      bookingId: input.bookingId,
      status: nextStatus,
      idempotent: false,
    };
  });
}

async function rescheduleAmenityBookingCore({db, auth, data, now = Date.now}) {
  if (!auth?.uid) throw new RegistrationError('unauthenticated', 'Sign in to continue.');
  const raw = requireObject(data);
  requireAllowedKeys(raw, new Set(['bookingId', 'dateMs', 'timeSlot', 'timezoneOffsetMinutes']));
  const bookingId = requireDocumentId(raw.bookingId, 'Booking');
  const dateMs = requireMillis(raw.dateMs, 'dateMs');
  const timeSlot = requireTimeSlot(raw.timeSlot);
  const offset = raw.timezoneOffsetMinutes == null ? null : requireTimezoneOffset(raw.timezoneOffsetMinutes);
  return db.runTransaction(async tx => {
    const nowMs = reservation.trustedNow(now);
    const {resident, community} = await requireOperationalResident(db, auth, tx);
    const ref = db.collection('bookings').doc(bookingId), snapshot = await tx.get(ref), booking = snapshot.data();
    if (!snapshot.exists) throw new RegistrationError('not-found', 'Booking not found.');
    if (booking.userId !== auth.uid || booking.communityId !== resident.communityId) {
      throw new RegistrationError('permission-denied', 'Only the booking owner can reschedule this booking.');
    }
    if (!ACTIVE_BOOKING_STATUSES.has(clean(booking.status).toLowerCase()) || reservation.expired(booking, nowMs)) {
      throw new RegistrationError('failed-precondition', 'This reservation is no longer eligible for rescheduling.');
    }
    const entitlement = await resolveCommunitySubscriptionCore({db, communityId:resident.communityId, transaction:tx});
    if (!subscriptionCanUseFeature(entitlement, 'facilityBooking', nowMs)) {
      throw new RegistrationError('permission-denied', 'Facility booking access is unavailable.');
    }
    if (booking.cancellationStatus === 'requested' || ((booking.amountMinor ?? (booking.price || 0)*100)>0 && booking.paymentStatus!=='paid')) {
      throw new RegistrationError('failed-precondition','Paid bookings require verified payment, and cancellation requests must be resolved before rescheduling.');
    }
    const oldZone = booking.bookingTimeZone || requireCommunityTimeZone(community);
    reservation.requireUpcoming(booking, oldZone, nowMs);
    const zone = requireCommunityTimeZone(community);
    const amenity = requireAmenityData(await tx.get(db.collection('amenities').doc(requireDocumentId(booking.amenityId, 'Amenity'))), resident);
    if (!amenity.timeSlots.includes(timeSlot)) throw new RegistrationError('failed-precondition', 'The selected slot is unavailable.');
    const people = positivePeople(booking.numberOfPeople);
    if (people > amenity.maxCapacity) throw new RegistrationError('failed-precondition', 'The group exceeds facility capacity.');
    const day = dayBounds(dateMs, zone, offset);
    const startMs = reservation.bookingStart(day.key, ((booking.amountMinor ?? (booking.price||0)*100)===0 && !/^\d/.test(timeSlot))?'00:00 - 00:01':timeSlot, zone);
    if (startMs <= nowMs) throw new RegistrationError('failed-precondition', 'The selected slot has already started.');
    const type = clean(booking.bookingType || 'daily').toLowerCase();
    if (!BOOKING_TYPES.has(type)) throw new RegistrationError('failed-precondition', 'Booking type requires reconciliation.');
    if (type !== 'daily') {
      const from = booking.subscriptionStartDate?.toMillis?.(), until = booking.subscriptionEndDate?.toMillis?.();
      if (!Number.isSafeInteger(from) || !Number.isSafeInteger(until) || startMs < from || startMs >= until) {
        throw new RegistrationError('failed-precondition', 'The new slot must remain within the original package validity.');
      }
    }
    const price = packagePrice(amenity, type, effectiveDailyPrice(amenity, resident));
    const minor = Math.round(price * 100);
    if (booking.amountMinor == null && (typeof booking.price !== 'number' || !Number.isFinite(booking.price) || Math.abs(booking.price * 100 - Math.round(booking.price * 100)) > 0.000001)) {
      throw new RegistrationError('failed-precondition', 'Original booking price requires reconciliation.');
    }
    const originalMinor = booking.amountMinor ?? (typeof booking.price === 'number' ? Math.round(booking.price * 100) : null);
    if (!Number.isSafeInteger(originalMinor) || Math.abs(price * 100 - minor) > 0.000001 || minor !== originalMinor) {
      throw new RegistrationError('failed-precondition', 'Rescheduling requires the same total booking price.');
    }
    const dayKey = bookingDayKey(resident.communityId, booking.amenityId, day.key);
    const newSlotKey = bookingSlotKey(dayKey, timeSlot);
    const oldDay = booking.bookingDateKey || localDateKeyFromMillis(booking.date.toMillis(), oldZone);
    const oldDayKey = booking.bookingDayKey || bookingDayKey(resident.communityId, booking.amenityId, oldDay);
    const oldSlotKey = booking.bookingSlotKey || bookingSlotKey(oldDayKey, booking.timeSlot);
    const guards = [...new Set([oldSlotKey,newSlotKey])].map(key => db.collection('amenityBookingSlots').doc(key));
    for (const guard of guards) await tx.get(guard);
    const otherBookings = (await scopedBookingQuery(db, resident, booking.amenityId, [day], zone, tx, nowMs)).filter(b => b.id !== bookingId);
    const available = availabilityForSlot(amenity, otherBookings, timeSlot, people);
    if (!available.available) throw new RegistrationError('failed-precondition', available.reason || 'Slot unavailable.');
    // Recheck deadlines after all reads, before publishing any reservation move.
    reservation.requireUpcoming(booking, oldZone, reservation.trustedNow(now));
    if (startMs <= reservation.trustedNow(now) || reservation.expired(booking, reservation.trustedNow(now))) {
      throw new RegistrationError('failed-precondition', 'Reservation eligibility changed. Refresh availability.');
    }
    const patch = {date:Timestamp.fromMillis(day.startMs),bookingDateKey:day.key,bookingDayKey:dayKey,
      bookingSlotKey:newSlotKey,bookingTimeZone:zone,bookingStartAt:Timestamp.fromMillis(startMs),timeSlot,
      updatedAt:FieldValue.serverTimestamp()};
    if (type === 'daily') {
      patch.subscriptionStartDate = Timestamp.fromMillis(day.startMs);
      patch.subscriptionEndDate = Timestamp.fromMillis(day.startMs);
    }
    if (reservation.managed(booking) && booking.paymentStatus === 'awaiting_payment') {
      patch.reservationExpiresAt = Timestamp.fromMillis(Math.min(reservation.expiresAt(booking),startMs));
    }
    for (const guard of guards) tx.set(guard,{communityId:resident.communityId,amenityId:booking.amenityId,updatedAt:FieldValue.serverTimestamp()},{merge:true});
    tx.update(ref,patch);
    return {bookingId,status:booking.status,paymentStatus:booking.paymentStatus || null,
      bookingDateKey:day.key,timeSlot,bookingStartAtMs:startMs,
      reservationExpiresAtMs:patch.reservationExpiresAt?.toMillis() ?? booking.reservationExpiresAt?.toMillis?.() ?? null};
  });
}

module.exports = {
  requireOperationalResident, scopedBookingQuery, bookingSlotKey, bookingDayKey, availabilityForSlot, requireAmenityData,
  // Pure helpers exported for date-contract regression tests.
  requestedDateKey,
  dayBounds,
  enumerateDays,
  ACTIVE_BOOKING_STATUSES,
  getAmenityAvailabilityCore,
  createAmenityBookingCore,
  cancelAmenityBookingCore,
  rescheduleAmenityBookingCore,
};

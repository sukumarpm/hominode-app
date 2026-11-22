const {
  FieldValue,
} = require("firebase-admin/firestore");

const {
  RegistrationError,
} = require("./register_resident");

const {
  normalizeCommunityId,
  normalizeSlug,
  validateTenantMetadata,
  requireActiveSuperAdmin,
  rejectLegacyDuplicate,
  reservationRef,
} = require("./tenant_management");
const {validateCommunityInvoiceCode} = require("./invoice_numbering");

const validateCommunityInput = (data) => {
  if (!data || typeof data !== "object" || Array.isArray(data)) {
    throw new RegistrationError("invalid-argument", "Invalid community request.");
  }
  const hasCommunityCode = Object.hasOwn(data, "communityCode");
  const tenantData = {...data};
  delete tenantData.communityCode;
  const input = validateTenantMetadata(tenantData, { requireTimeZone: true });
  if (!hasCommunityCode) return input;
  let communityCode;
  try {
    communityCode = validateCommunityInvoiceCode(data.communityCode);
  } catch (_) {
    throw new RegistrationError("invalid-argument", "A valid immutable community invoice code is required.");
  }
  return {...input, communityCode};
};

function locationsMatch(existing, expected) {
  const existingConfigured =
    existing.locationConfigured === true;

  const expectedConfigured =
    expected.locationConfigured === true;

  if (existingConfigured !== expectedConfigured) {
    return false;
  }

  if (!expectedConfigured) {
    return true;
  }

  const existingLocation = existing.location;
  const expectedLocation = expected.location;

  if (
    !existingLocation ||
    !expectedLocation
  ) {
    return false;
  }

  return (
    existingLocation.latitude ===
    expectedLocation.latitude &&
    existingLocation.longitude ===
    expectedLocation.longitude &&
    existingLocation.formattedAddress ===
    expectedLocation.formattedAddress &&
    (existingLocation.placeId ?? null) ===
    (expectedLocation.placeId ?? null) &&
    existingLocation.attendanceRadiusMeters ===
    expectedLocation.attendanceRadiusMeters
  );
}

function isIdempotentCommunity(
  existing,
  expected,
  creatorUid,
) {
  if (Object.hasOwn(expected, "communityCode") &&
      existing.communityCode !== expected.communityCode) {
    return false;
  }
  return (
    existing.name === expected.name &&
    existing.slug === expected.slug &&
    (existing.websitePath ?? existing.slug) ===
    expected.websitePath &&
    existing.timeZone === expected.timeZone &&
    existing.isActive === true &&
    existing.createdBy === creatorUid &&
    locationsMatch(existing, expected)
  );
}

async function createCommunityCore({
  db,
  auth,
  data,
}) {
  const uid = await requireActiveSuperAdmin(
    db,
    auth,
  );

  const input =
    validateCommunityInput(data);

  await rejectLegacyDuplicate(
    db,
    "slug",
    input.slug,
    input.communityId,
  );

  await rejectLegacyDuplicate(
    db,
    "websitePath",
    input.websitePath,
    input.communityId,
  );

  const communityRef = db
    .collection("communities")
    .doc(input.communityId);

  return db.runTransaction(
    async (transaction) => {
      const community =
        await transaction.get(
          communityRef,
        );

      const codeSnapshot =
        Object.hasOwn(input, "communityCode")
          ? await transaction.get(
              db.collection("communityInvoiceCodes").doc(input.communityCode),
            )
          : null;

      if (community.exists) {
        if (Object.hasOwn(input, "communityCode") &&
            community.data().communityCode != null &&
            community.data().communityCode !== input.communityCode) {
          throw new RegistrationError(
            "failed-precondition",
            "This community already has an immutable invoice code.",
          );
        }
        if (Object.hasOwn(input, "communityCode") &&
            community.data().communityCode == null) {
          throw new RegistrationError(
            "failed-precondition",
            "Existing communities must use the explicit invoice-code registration procedure.",
          );
        }
        if (Object.hasOwn(input, "communityCode")) {
          if (!codeSnapshot?.exists ||
              codeSnapshot.data()?.communityId !== input.communityId ||
              codeSnapshot.data()?.communityCode !== input.communityCode ||
              codeSnapshot.data()?.schemaVersion !== 1) {
            throw new RegistrationError(
              "failed-precondition",
              "The community invoice-code registry is inconsistent.",
            );
          }
        }
        if (
          !isIdempotentCommunity(
            community.data(),
            input,
            uid,
          )
        ) {
          throw new RegistrationError(
            "already-exists",
            "A conflicting community already exists.",
          );
        }

        return {
          communityId: input.communityId,
          idempotent: true,
        };
      }

      const slugRef = reservationRef(
        db,
        "slugs",
        input.slug,
      );

      const pathRef = reservationRef(
        db,
        "websitePaths",
        input.websitePath,
      );

      const slugSnapshot = await transaction.get(slugRef);
      const pathSnapshot = await transaction.get(pathRef);
      const codeRef = input.communityCode
        ? db.collection("communityInvoiceCodes").doc(input.communityCode)
        : null;
      const newCodeSnapshot = codeRef ? await transaction.get(codeRef) : null;

      if (newCodeSnapshot?.exists) {
        throw new RegistrationError(
          "already-exists",
          "Another community already uses this community invoice code.",
        );
      }

      if (slugSnapshot.exists) {
        throw new RegistrationError(
          "already-exists",
          "Another community already uses this slug.",
        );
      }

      if (pathSnapshot.exists) {
        throw new RegistrationError(
          "already-exists",
          "Another community already uses this websitePath.",
        );
      }

      transaction.set(
        slugRef,
        {
          communityId:
            input.communityId,
        },
      );

      transaction.set(
        pathRef,
        {
          communityId:
            input.communityId,
        },
      );
      if (codeRef) {
        const registeredAt = FieldValue.serverTimestamp();
        transaction.set(codeRef, {
          schemaVersion: 1,
          communityId: input.communityId,
          communityCode: input.communityCode,
          registeredAt,
        });
      }

      const {
        communityId,
        ...metadata
      } = input;

      const createData = {
        ...metadata,

        // New communities without a location
        // explicitly start unconfigured.
        locationConfigured:
          metadata.locationConfigured === true,

        isActive: true,

        createdAt:
          FieldValue.serverTimestamp(),

        updatedAt:
          FieldValue.serverTimestamp(),

        createdBy: uid,
      };

      if (input.communityCode) {
        createData.communityCode = input.communityCode;
        createData.communityCodeRegisteredAt = FieldValue.serverTimestamp();
      }

      if (metadata.location) {
        createData.location = {
          ...metadata.location,
          updatedAt:
            FieldValue.serverTimestamp(),
        };
      } else {
        delete createData.location;
      }

      transaction.set(
        communityRef,
        createData,
      );

      return {
        communityId,
        idempotent: false,
      };
    },
  );
}

module.exports = {
  normalizeCommunityId,
  normalizeSlug,
  validateCommunityInput,
  locationsMatch,
  isIdempotentCommunity,
  createCommunityCore,
};
enum SingleAppRole {
  resident('Resident'),
  admin('Admin'),
  security('Security');

  const SingleAppRole(this.label);
  final String label;
}

/// Returns a safe user-facing error, or null after verified staff access.
typedef StaffOtpVerifier = Future<String?> Function(
  SingleAppRole role,
  String code,
  String? verificationId,
);

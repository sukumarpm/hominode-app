String text(Object? v) => v is String ? v.trim() : '';
String category(Map<String, dynamic> d) {
  final v = text(
    d['slotCategory'] ?? d['slotType'] ?? d['vehicleType'] ?? d['type'],
  ).toLowerCase().replaceAll(RegExp(r'[_-]'), ' ');
  return ['bike', 'scooter', 'two wheeler', 'twowheeler'].contains(v)
      ? 'Two Wheeler'
      : v == 'car'
      ? 'Car'
      : 'Unknown';
}

class ParkingRecord {
  const ParkingRecord(this.id, this.data);
  final String id;
  final Map<String, dynamic> data;
  String get number => text(data['slotNumber']);
  String get type => category(data);
  bool get assigned {
    final s = text(data['allocationStatus']).toLowerCase();
    return s == 'assigned' ||
        (s != 'unassigned' && text(data['status']).toLowerCase() == 'occupied');
  }

  String get vehicle => text(
    data['vehicleNumber'] ?? data['plateNumber'] ?? data['registrationNumber'],
  );
  bool get associated =>
      vehicle.isNotEmpty || text(data['vehicleId']).isNotEmpty;
  String get building => text(
    data['buildingName'] ?? data['buildingId'] ?? data['allocatedBuildingId'],
  );
  String get flat => text(
    data['allocatedUnitLabel'] ??
        data['allocatedFlatId'] ??
        data['flatId'] ??
        data['unitId'],
  );
  bool matches(String term) => [
    number,
    vehicle,
    building,
    flat,
  ].any((s) => normalized(s).contains(normalized(term)));
}

String normalized(String value) =>
    value.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

class ParkingVerificationData {
  const ParkingVerificationData(
    this.slots,
    this.vehicles, {
    this.loading = false,
  });
  final bool loading;
  final List<ParkingRecord> slots;
  final List<Map<String, dynamic>> vehicles;
  String vehicleResult(String query) {
    final matches = vehicles
        .where(
          (v) =>
              normalized(
                text(
                  v['vehicleNumber'] ??
                      v['plateNumber'] ??
                      v['registrationNumber'],
                ),
              ) ==
              normalized(query),
        )
        .toList();
    if (matches.isEmpty) {
      return 'Vehicle registration not found in your permitted scope.';
    }
    final associated = slots.any(
      (s) =>
          s.assigned &&
          matches.any(
            (v) =>
                text(s.data['vehicleId']) == text(v['_id']) ||
                normalized(s.vehicle) == normalized(query),
          ),
    );
    return associated
        ? 'Registered vehicle with an associated parking slot.'
        : 'Registered vehicle without an associated parking slot.';
  }
}

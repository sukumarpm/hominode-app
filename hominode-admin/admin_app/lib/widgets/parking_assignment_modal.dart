import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import '../services/building_service.dart';
import '../services/flat_service.dart';
import '../services/parking_service.dart';

class ParkingAssignmentModal extends StatefulWidget {
  const ParkingAssignmentModal({
    required this.slot,
    required this.buildings,
    required this.flatsForBuilding,
    required this.vehicles,
    required this.flatAllocationCounts,
    required this.onAssign,
    super.key,
  });

  final ParkingSlotModel slot;
  final List<BuildingModel> buildings;
  final Stream<List<FlatModel>> Function(String buildingId) flatsForBuilding;
  final List<VehicleModel> vehicles;
  final Map<String, int> flatAllocationCounts;
  final Future<void> Function({
    required String buildingId,
    required String flatId,
    String? vehicleId,
  })
  onAssign;

  @override
  State<ParkingAssignmentModal> createState() => _ParkingAssignmentModalState();
}

class _ParkingAssignmentModalState extends State<ParkingAssignmentModal> {
  String? _selectedBuildingId;
  String? _selectedFlatId;
  String? _selectedVehicleId;
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    final slotBuildingId = widget.slot.buildingId.trim();
    final hasSlotBuilding = widget.buildings.any((b) => b.id == slotBuildingId);
    _selectedBuildingId = hasSlotBuilding
        ? slotBuildingId
        : (widget.buildings.isNotEmpty ? widget.buildings.first.id : null);
  }

  @override
  Widget build(BuildContext context) {
    final selectedBuildingId = _selectedBuildingId;
    return Container(
      padding: EdgeInsets.fromLTRB(
        20.w,
        20.h,
        20.w,
        MediaQuery.of(context).viewInsets.bottom + 18.h,
      ),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20.r)),
      ),
      child: SafeArea(
        top: false,
        child: selectedBuildingId == null
            ? Text(
                'No authorized buildings found for this admin.',
                style: TextStyle(fontSize: 14.sp, color: const Color(0xFFB91C1C)),
              )
            : StreamBuilder<List<FlatModel>>(
                stream: widget.flatsForBuilding(selectedBuildingId),
                builder: (context, snapshot) {
                  final flats = snapshot.data ?? const <FlatModel>[];
                  if (_selectedFlatId != null &&
                      !flats.any((flat) => flat.id == _selectedFlatId)) {
                    _selectedFlatId = null;
                    _selectedVehicleId = null;
                  }
                  FlatModel? selectedFlat;
                  for (final flat in flats) {
                    if (flat.id == _selectedFlatId) {
                      selectedFlat = flat;
                      break;
                    }
                  }
                  final eligibleVehicles = _eligibleVehicles(selectedFlat);
                  if (_selectedVehicleId != null &&
                      !eligibleVehicles.any((vehicle) => vehicle.id == _selectedVehicleId)) {
                    _selectedVehicleId = null;
                  }
                  final allocationCount = selectedFlat == null
                      ? null
                      : (widget.flatAllocationCounts[selectedFlat.id] ?? 0);

                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Assign Parking',
                              style: TextStyle(
                                fontSize: 18.sp,
                                fontWeight: FontWeight.w700,
                                color: const Color(0xFF111827),
                              ),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close),
                            onPressed: _isSubmitting ? null : () => Navigator.pop(context),
                          ),
                        ],
                      ),
                      SizedBox(height: 8.h),
                      Text(
                        'Slot ${widget.slot.slotNumber} • ${widget.slot.canonicalSlotType}',
                        style: TextStyle(fontSize: 12.sp, color: const Color(0xFF6B7280)),
                      ),
                      SizedBox(height: 18.h),
                      _buildBuildingSelector(),
                      SizedBox(height: 14.h),
                      _buildFlatSelector(flats),
                      SizedBox(height: 10.h),
                      if (allocationCount != null)
                        Text(
                          'Existing parking allocations for selected unit: $allocationCount',
                          style: TextStyle(fontSize: 12.sp, color: const Color(0xFF334155)),
                        ),
                      SizedBox(height: 14.h),
                      _buildVehicleSelector(eligibleVehicles),
                      SizedBox(height: 16.h),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: _isSubmitting ? null : () => Navigator.pop(context),
                              child: const Text('Cancel'),
                            ),
                          ),
                          SizedBox(width: 10.w),
                          Expanded(
                            child: FilledButton(
                              key: const Key('parking-assign-confirm'),
                              onPressed: _isSubmitting || _selectedFlatId == null
                                  ? null
                                  : _submit,
                              child: _isSubmitting
                                  ? SizedBox(
                                      width: 18.w,
                                      height: 18.h,
                                      child: const CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : const Text('Assign'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  );
                },
              ),
      ),
    );
  }

  Widget _buildBuildingSelector() {
    final selected = _selectedBuildingId;
    return DropdownButtonFormField<String>(
      key: const Key('parking-assign-building'),
      initialValue: selected,
      decoration: const InputDecoration(
        labelText: 'Building',
        border: OutlineInputBorder(),
      ),
      items: widget.buildings
          .map(
            (building) => DropdownMenuItem<String>(
              value: building.id,
              child: Text(building.name),
            ),
          )
          .toList(),
      onChanged: _isSubmitting
          ? null
          : (value) {
              if (value == null) return;
              setState(() {
                _selectedBuildingId = value;
                _selectedFlatId = null;
                _selectedVehicleId = null;
              });
            },
    );
  }

  Widget _buildFlatSelector(List<FlatModel> flats) => DropdownButtonFormField<String>(
        key: const Key('parking-assign-flat'),
        initialValue: _selectedFlatId,
        decoration: const InputDecoration(
          labelText: 'Flat / Unit',
          border: OutlineInputBorder(),
        ),
        hint: const Text('Select a unit'),
        items: flats
            .map(
              (flat) => DropdownMenuItem<String>(
                value: flat.id,
                child: Text('${flat.flatId} • Floor ${flat.floor}'),
              ),
            )
            .toList(),
        onChanged: _isSubmitting
            ? null
            : (value) {
                setState(() {
                  _selectedFlatId = value;
                  _selectedVehicleId = null;
                });
              },
      );

  Widget _buildVehicleSelector(List<VehicleModel> vehicles) {
    final entries = <DropdownMenuItem<String?>>[
      const DropdownMenuItem<String?>(
        value: null,
        child: Text('No vehicle association'),
      ),
      ...vehicles.map(
        (vehicle) => DropdownMenuItem<String?>(
          value: vehicle.id,
          child: Text('${vehicle.vehicleNumber} • ${vehicle.canonicalVehicleType}'),
        ),
      ),
    ];

    return DropdownButtonFormField<String?>(
      key: const Key('parking-assign-vehicle'),
      initialValue: _selectedVehicleId,
      decoration: const InputDecoration(
        labelText: 'Vehicle (optional)',
        border: OutlineInputBorder(),
      ),
      items: entries,
      onChanged: _isSubmitting
          ? null
          : (value) {
              setState(() => _selectedVehicleId = value);
            },
    );
  }

  List<VehicleModel> _eligibleVehicles(FlatModel? selectedFlat) {
    if (selectedFlat == null) return const [];
    final flatDocId = selectedFlat.id;
    final label = selectedFlat.flatId;
    final allowedType = widget.slot.canonicalSlotType;

    bool belongsToFlat(VehicleModel vehicle) {
      final values = <String>{
        if (vehicle.flatId != null) vehicle.flatId!.trim(),
        if (vehicle.unitId != null) vehicle.unitId!.trim(),
        if (vehicle.assignedFlatId != null) vehicle.assignedFlatId!.trim(),
        ...vehicle.authorizedFlatIds.map((value) => value.trim()),
        ...vehicle.authorizedUnitIds.map((value) => value.trim()),
        ...vehicle.authorizedFlats.map((value) => value.trim()),
      };
      return values.contains(flatDocId) || values.contains(label);
    }

    return widget.vehicles
        .where(
          (vehicle) =>
              vehicle.canonicalVehicleType == allowedType && belongsToFlat(vehicle),
        )
        .toList()
      ..sort((a, b) => a.vehicleNumber.compareTo(b.vehicleNumber));
  }

  Future<void> _submit() async {
    final selectedBuildingId = _selectedBuildingId;
    final selectedFlatId = _selectedFlatId;
    if (selectedBuildingId == null || selectedFlatId == null) return;

    setState(() => _isSubmitting = true);
    try {
      await widget.onAssign(
        buildingId: selectedBuildingId,
        flatId: selectedFlatId,
        vehicleId: _selectedVehicleId,
      );
      if (mounted) Navigator.pop(context);
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }
}

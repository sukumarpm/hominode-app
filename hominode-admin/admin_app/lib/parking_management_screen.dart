import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter/services.dart';

import 'desktop/admin_desktop_page_frame.dart';
import 'widgets/standard_bottom_nav.dart';
import 'widgets/standard_header.dart';
import 'widgets/add_parking_slot_modal.dart';
import 'widgets/parking_assignment_modal.dart';
import 'widgets/parking_slot_illustrations.dart';
import 'services/building_service.dart';
import 'services/flat_service.dart';
import 'services/parking_service.dart';

class ParkingManagementScreenEnhanced extends StatefulWidget {
  const ParkingManagementScreenEnhanced({
    this.parkingService,
    this.buildingService,
    this.flatService,
    this.parkingSlotsStream,
    this.vehiclesStream,
    this.violationsStream,
    this.buildingsStream,
    this.flatsForBuildingStream,
    this.flatsForBuildingFromServer,
    this.allocateSlot,
    this.setVehicleAssociation,
    this.unallocateSlot,
    this.updateSlotMetadata,
    this.deleteSlot,
    this.resolveViolationAction,
    super.key,
  });

  final ParkingService? parkingService;
  final BuildingService? buildingService;
  final FlatService? flatService;
  final Stream<List<ParkingSlotModel>>? parkingSlotsStream;
  final Stream<List<VehicleModel>>? vehiclesStream;
  final Stream<List<ParkingViolationModel>>? violationsStream;
  final Stream<List<BuildingModel>>? buildingsStream;
  final Stream<List<FlatModel>> Function(String buildingId)? flatsForBuildingStream;
  final Future<List<FlatModel>> Function(String buildingId)?
      flatsForBuildingFromServer;
  final Future<dynamic> Function({
    required String slotId,
    required String flatId,
    String? vehicleId,
  })? allocateSlot;
  final Future<dynamic> Function({
    required String slotId,
    String? vehicleId,
  })? setVehicleAssociation;
  final Future<dynamic> Function(String slotId)? unallocateSlot;
  final Future<void> Function(
    String slotId, {
    String? slotNumber,
    String? slotType,
    String? notes,
  })? updateSlotMetadata;
  final Future<void> Function(String slotId)? deleteSlot;
  final Future<void> Function(String violationId)? resolveViolationAction;

  @override
  State<ParkingManagementScreenEnhanced> createState() =>
      _ParkingManagementScreenEnhancedState();
}

class _ParkingManagementScreenEnhancedState
    extends State<ParkingManagementScreenEnhanced> {
  ParkingService? _defaultParkingService;
  BuildingService? _defaultBuildingService;
  FlatService? _defaultFlatService;

  ParkingService get _parkingService =>
      widget.parkingService ?? (_defaultParkingService ??= ParkingService());
  BuildingService get _buildingService =>
      widget.buildingService ?? (_defaultBuildingService ??= BuildingService());
  FlatService get _flatService =>
      widget.flatService ?? (_defaultFlatService ??= FlatService());

  final TextEditingController _searchController = TextEditingController();

  int _currentTab = 0;
  String _searchQuery = '';
  String _slotTypeFilter = 'All';
  String _assignmentFilter = 'All';
  String _buildingFilter = 'All';

  final Set<String> _busySlotIds = <String>{};

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _onTabChanged(int index) {
    if (index == _currentTab) return;
    HapticFeedback.selectionClick();
    setState(() => _currentTab = index);
  }

  @override
  Widget build(BuildContext context) {
    final isDesktop = AdminDesktopPresentationScope.isActive(context);
    if (isDesktop) {
      return AdminDesktopPageFrame(
        title: 'Parking',
        subtitle: 'Manage parking slots, assignments, vehicles, and violations.',
        actions: [
          AdminDesktopPrimaryAction(
            label: 'Add Parking Slot',
            icon: Icons.add_road_outlined,
            onPressed: _showAddParkingSlotModal,
          ),
        ],
        child: SingleChildScrollView(
          child: _buildContent(showMobileHeader: false),
        ),
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF7F7F7),
      body: CustomScrollView(
        physics: const BouncingScrollPhysics(),
        slivers: [
          const StandardHeader(title: 'Parking Management'),
          SliverToBoxAdapter(child: _buildContent(showMobileHeader: true)),
        ],
      ),
      bottomNavigationBar: const StandardBottomNav(selectedIndex: 5),
    );
  }

  Stream<List<ParkingSlotModel>> _parkingSlotsStream() =>
      widget.parkingSlotsStream ?? _parkingService.getParkingSlots();

  Stream<List<VehicleModel>> _vehiclesStream() =>
      widget.vehiclesStream ?? _parkingService.getVehicles();

  Stream<List<ParkingViolationModel>> _violationsStream() =>
      widget.violationsStream ?? _parkingService.getViolations();

  Stream<List<BuildingModel>> _buildingsStream() =>
      widget.buildingsStream ?? _buildingService.getBuildings();

  Stream<List<FlatModel>> _flatsForBuildingStream(String buildingId) =>
      widget.flatsForBuildingStream?.call(buildingId) ??
      _flatService.getFlatsForBuilding(buildingId);

  Future<List<FlatModel>> _flatsForBuildingFromServer(String buildingId) =>
      widget.flatsForBuildingFromServer?.call(buildingId) ??
      _flatService.getFlatsForBuildingFromServer(buildingId);

  Widget _buildContent({required bool showMobileHeader}) => StreamBuilder<List<ParkingSlotModel>>(
        stream: _parkingSlotsStream(),
        builder: (context, slotsSnapshot) => StreamBuilder<List<VehicleModel>>(
          stream: _vehiclesStream(),
          builder: (context, vehiclesSnapshot) =>
              StreamBuilder<List<ParkingViolationModel>>(
            stream: _violationsStream(),
            builder: (context, violationsSnapshot) =>
                StreamBuilder<List<BuildingModel>>(
              stream: _buildingsStream(),
              builder: (context, buildingsSnapshot) {
                if (slotsSnapshot.connectionState == ConnectionState.waiting ||
                    vehiclesSnapshot.connectionState ==
                        ConnectionState.waiting ||
                    violationsSnapshot.connectionState ==
                        ConnectionState.waiting ||
                    buildingsSnapshot.connectionState ==
                        ConnectionState.waiting) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 40),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }

                final slots = slotsSnapshot.data ?? const <ParkingSlotModel>[];
                final vehicles =
                    vehiclesSnapshot.data ?? const <VehicleModel>[];
                final violations =
                    violationsSnapshot.data ?? const <ParkingViolationModel>[];
                final buildings =
                    buildingsSnapshot.data ?? const <BuildingModel>[];

                final buildingNames = <String, String>{
                  for (final building in buildings) building.id: building.name,
                };
                final allocationCounts = _buildFlatAllocationCounts(slots);
                final filteredSlots = _filterSlots(
                  slots: slots,
                  buildingNames: buildingNames,
                );

                return Padding(
                  padding: EdgeInsets.fromLTRB(16.w, 16.h, 16.w, 24.h),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (showMobileHeader) _buildSectionHeader(),
                      if (showMobileHeader) SizedBox(height: 14.h),
                      _buildSearchBar(),
                      SizedBox(height: 14.h),
                      _buildSummaryCards(slots),
                      SizedBox(height: 14.h),
                      _buildUnauthorizedVehicleAlert(violations),
                      SizedBox(height: 14.h),
                      _buildTabBar(),
                      SizedBox(height: 14.h),
                      _buildTabContent(
                        filteredSlots: filteredSlots,
                        allSlots: slots,
                        vehicles: vehicles,
                        violations: violations,
                        buildings: buildings,
                        buildingNames: buildingNames,
                        flatAllocationCounts: allocationCounts,
                      ),
                      SizedBox(height: showMobileHeader ? 90.h : 20.h),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );

  Widget _buildSectionHeader() => LayoutBuilder(
        builder: (context, constraints) {
          final button = ElevatedButton.icon(
            onPressed: _showAddParkingSlotModal,
            icon: Icon(Icons.add, size: 18.w),
            label: const Text('Add'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF0E4778),
              foregroundColor: Colors.white,
              elevation: 0,
              padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 8.h),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18.r),
              ),
            ),
          );
          if (constraints.maxWidth < 340.w) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Parking Slots',
                  style: TextStyle(
                    fontSize: 18.sp,
                    fontWeight: FontWeight.w700,
                    color: const Color(0xFF111111),
                  ),
                ),
                SizedBox(height: 10.h),
                button,
              ],
            );
          }
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Parking Slots',
                  style: TextStyle(
                    fontSize: 18.sp,
                    fontWeight: FontWeight.w700,
                    color: const Color(0xFF111111),
                  ),
                ),
              ),
              SizedBox(width: 8.w),
              button,
            ],
          );
        },
      );

  Widget _buildSearchBar() => TextField(
        key: const Key('parking-search-input'),
        controller: _searchController,
        onChanged: (value) => setState(() => _searchQuery = value),
        style: TextStyle(fontSize: 14.sp, color: const Color(0xFF111111)),
        decoration: InputDecoration(
          hintText: 'Search slot, building/unit or vehicle number...',
          hintStyle: TextStyle(fontSize: 14.sp, color: const Color(0xFF9CA3AF)),
          prefixIcon:
              Icon(Icons.search, color: const Color(0xFF9CA3AF), size: 20.w),
          filled: true,
          fillColor: const Color(0xFFF3F4F6),
          contentPadding:
              EdgeInsets.symmetric(horizontal: 14.w, vertical: 12.h),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12.r),
            borderSide: BorderSide.none,
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12.r),
            borderSide: const BorderSide(color: Color(0xFF0E4778), width: 1),
          ),
        ),
      );

  Widget _buildSummaryCards(List<ParkingSlotModel> slots) {
    final totalSlots = slots.length;
    final assigned = slots.where((slot) => slot.isAssigned).length;
    final unassigned = totalSlots - assigned;
    final carSlots =
        slots.where((slot) => slot.canonicalSlotType == 'Car').length;
    final twoWheelerSlots =
        slots.where((slot) => slot.canonicalSlotType == 'Two Wheeler').length;

    return Wrap(
      spacing: 10.w,
      runSpacing: 10.h,
      children: [
        _summaryCard('Total Slots', totalSlots, const Color(0xFF0E4778),
            Icons.local_parking_outlined),
        _summaryCard(
            'Assigned', assigned, const Color(0xFF16A34A), Icons.task_alt),
        _summaryCard('Unassigned', unassigned, const Color(0xFF64748B),
            Icons.remove_road_outlined),
        _summaryCard('Car Slots', carSlots, const Color(0xFF1D4ED8),
            Icons.directions_car_outlined),
        _summaryCard('Two Wheeler', twoWheelerSlots, const Color(0xFF166534),
            Icons.two_wheeler_outlined),
      ],
    );
  }

  Widget _summaryCard(
    String label,
    int count,
    Color color,
    IconData icon,
  ) {
    final width = (MediaQuery.of(context).size.width - 48.w) / 2;
    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: 140.w, maxWidth: width),
      child: Container(
        key: Key('parking-summary-$label'),
        padding: EdgeInsets.all(12.w),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12.r),
          border: Border.all(color: const Color(0xFFE2E8F0)),
          boxShadow: const [
            BoxShadow(
              color: Color(0x14000000),
              blurRadius: 8,
              offset: Offset(0, 3),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 16.w, color: color),
                SizedBox(width: 8.w),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 11.sp,
                      color: const Color(0xFF64748B),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            SizedBox(height: 8.h),
            Text(
              '$count',
              style: TextStyle(
                fontSize: 20.sp,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildUnauthorizedVehicleAlert(List<ParkingViolationModel> violations) {
    if (violations.isEmpty) return const SizedBox.shrink();
    final violation = violations.first;

    return Container(
      padding: EdgeInsets.all(12.w),
      decoration: BoxDecoration(
        color: const Color(0xFFEF4444).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12.r),
        border: Border.all(
          color: const Color(0xFFEF4444).withValues(alpha: 0.3),
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.warning_amber_rounded,
            color: const Color(0xFFEF4444),
            size: 20.w,
          ),
          SizedBox(width: 12.w),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Unauthorized Vehicle Alert',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: const Color(0xFFEF4444),
                    fontSize: 13.sp,
                  ),
                ),
                SizedBox(height: 4.h),
                Text(
                  'Vehicle: ${violation.vehicleNumber}',
                  style: TextStyle(
                    fontSize: 12.sp,
                    color: const Color(0xFF6B7280),
                  ),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: () => _resolveViolation(violation.id),
            child: Text(
              'Resolve',
              style: TextStyle(
                color: const Color(0xFFEF4444),
                fontSize: 12.sp,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTabBar() => Container(
        decoration: BoxDecoration(
          color: const Color(0xFFF3F4F6),
          borderRadius: BorderRadius.circular(12.r),
        ),
        child: Row(
          children: [
            _buildTabButton('Slots', 0),
            _buildTabButton('Vehicles', 1),
            _buildTabButton('Violations', 2),
          ],
        ),
      );

  Widget _buildTabButton(String label, int index) {
    final isActive = _currentTab == index;
    return Expanded(
      child: GestureDetector(
        onTap: () => _onTabChanged(index),
        child: Container(
          padding: EdgeInsets.symmetric(vertical: 12.h),
          decoration: BoxDecoration(
            color: isActive ? const Color(0xFF0E4778) : Colors.transparent,
            borderRadius: BorderRadius.circular(10.r),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14.sp,
              fontWeight: FontWeight.w600,
              color: isActive ? Colors.white : const Color(0xFF6B7280),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTabContent({
    required List<ParkingSlotModel> filteredSlots,
    required List<ParkingSlotModel> allSlots,
    required List<VehicleModel> vehicles,
    required List<ParkingViolationModel> violations,
    required List<BuildingModel> buildings,
    required Map<String, String> buildingNames,
    required Map<String, int> flatAllocationCounts,
  }) {
    switch (_currentTab) {
      case 0:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildSlotFilterControls(buildings),
            SizedBox(height: 12.h),
            _buildSlotsTab(
              filteredSlots: filteredSlots,
              allVehicles: vehicles,
              buildings: buildings,
              buildingNames: buildingNames,
              flatAllocationCounts: flatAllocationCounts,
            ),
          ],
        );
      case 1:
        return _buildVehiclesTab(vehicles);
      case 2:
        return _buildViolationsTab(violations);
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _buildSlotFilterControls(List<BuildingModel> buildings) => LayoutBuilder(
        builder: (context, constraints) {
          final filters = [
            DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: _slotTypeFilter,
              decoration: const InputDecoration(border: OutlineInputBorder()),
              hint: const Text('Category'),
              items: const [
                DropdownMenuItem(value: 'All', child: Text('All')),
                DropdownMenuItem(value: 'Car', child: Text('Car')),
                DropdownMenuItem(
                  value: 'Two Wheeler',
                  child: Text('2 Wheeler'),
                ),
              ],
              onChanged: (value) {
                if (value == null) return;
                setState(() => _slotTypeFilter = value);
              },
            ),
            DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: _assignmentFilter,
              decoration: const InputDecoration(border: OutlineInputBorder()),
              hint: const Text('Assignment'),
              items: const [
                DropdownMenuItem(value: 'All', child: Text('All')),
                DropdownMenuItem(value: 'Assigned', child: Text('Assigned')),
                DropdownMenuItem(
                  value: 'Unassigned',
                  child: Text('Unassigned'),
                ),
              ],
              onChanged: (value) {
                if (value == null) return;
                setState(() => _assignmentFilter = value);
              },
            ),
            DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: _buildingFilter,
              decoration: const InputDecoration(border: OutlineInputBorder()),
              hint: const Text('Building'),
              items: [
                const DropdownMenuItem(value: 'All', child: Text('All')),
                ...buildings.map(
                  (building) => DropdownMenuItem(
                    value: building.id,
                    child: Text(building.name),
                  ),
                ),
              ],
              onChanged: (value) {
                if (value == null) return;
                setState(() => _buildingFilter = value);
              },
            ),
          ];

          if (constraints.maxWidth < 560.w) {
            return Column(
              children: [
                for (final filter in filters) ...[
                  SizedBox(width: double.infinity, child: filter),
                  SizedBox(height: 10.h),
                ],
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: filters[0]),
              SizedBox(width: 10.w),
              Expanded(child: filters[1]),
              SizedBox(width: 10.w),
              Expanded(child: filters[2]),
            ],
          );
        },
      );

  Widget _buildSlotsTab({
    required List<ParkingSlotModel> filteredSlots,
    required List<VehicleModel> allVehicles,
    required List<BuildingModel> buildings,
    required Map<String, String> buildingNames,
    required Map<String, int> flatAllocationCounts,
  }) {
    if (filteredSlots.isEmpty) {
      return _buildEmptyState(
        icon: Icons.local_parking_outlined,
        label: 'No parking slots found',
      );
    }

    return ListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: filteredSlots.length,
      itemBuilder: (context, index) {
        final slot = filteredSlots[index];
        final isBusy = _busySlotIds.contains(slot.id);
        final buildingName = buildingNames[slot.buildingId] ?? slot.buildingId;
        return _buildSlotCard(
          slot: slot,
          isBusy: isBusy,
          buildingName: buildingName,
          buildings: buildings,
          allVehicles: allVehicles,
          flatAllocationCounts: flatAllocationCounts,
        );
      },
    );
  }

  Widget _buildSlotCard({
    required ParkingSlotModel slot,
    required bool isBusy,
    required String buildingName,
    required List<BuildingModel> buildings,
    required List<VehicleModel> allVehicles,
    required Map<String, int> flatAllocationCounts,
  }) {
    final assigned = slot.isAssigned;
    final statusColor =
        assigned ? const Color(0xFF16A34A) : const Color(0xFF64748B);
    final slotType = slot.canonicalSlotType;
    final illustrationType = assigned
        ? (slotType == 'Car'
            ? ParkingIllustrationType.car
            : ParkingIllustrationType.twoWheeler)
        : ParkingIllustrationType.empty;

    return Container(
      key: Key('parking-slot-card-${slot.id}'),
      margin: EdgeInsets.only(bottom: 12.h),
      padding: EdgeInsets.all(14.w),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14.r),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x12000000),
            blurRadius: 12,
            offset: Offset(0, 5),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Slot ${slot.slotNumber}',
                style: TextStyle(
                  fontSize: 16.sp,
                  fontWeight: FontWeight.w700,
                  color: const Color(0xFF111827),
                ),
              ),
              SizedBox(height: 8.h),
              Wrap(
                spacing: 8.w,
                runSpacing: 8.h,
                children: [
                  _chip(slotType, const Color(0xFF1D4ED8)),
                  _chip(assigned ? 'Assigned' : 'Unassigned', statusColor),
                ],
              ),
            ],
          ),
          SizedBox(height: 10.h),
          LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth < 430.w) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: double.infinity,
                      child: ParkingSlotIllustration(type: illustrationType),
                    ),
                    SizedBox(height: 10.h),
                    _slotMeta(slot, buildingName),
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 120.w,
                    child: ParkingSlotIllustration(type: illustrationType),
                  ),
                  SizedBox(width: 12.w),
                  Expanded(child: _slotMeta(slot, buildingName)),
                ],
              );
            },
          ),
          SizedBox(height: 12.h),
          Wrap(
            spacing: 8.w,
            runSpacing: 8.h,
            children: [
              if (!assigned)
                _actionButton(
                  key: Key('assign-slot-${slot.id}'),
                  icon: Icons.assignment_turned_in_outlined,
                  label: 'Assign Parking',
                  enabled: !isBusy,
                  onPressed: () => _showAssignModal(
                    slot: slot,
                    buildings: buildings,
                    allVehicles: allVehicles,
                    flatAllocationCounts: flatAllocationCounts,
                  ),
                ),
              if (assigned)
                _actionButton(
                  key: Key('view-slot-${slot.id}'),
                  icon: Icons.info_outline,
                  label: 'View Allocation',
                  enabled: !isBusy,
                  onPressed: () => _showAllocationDetails(slot, buildingName),
                ),
              if (assigned)
                _actionButton(
                  key: Key('vehicle-slot-${slot.id}'),
                  icon: Icons.directions_car_filled_outlined,
                  label: slot.vehicleId == null
                      ? 'Associate Vehicle'
                      : 'Change Vehicle',
                  enabled: !isBusy,
                  onPressed: () => _showVehicleAssociationModal(
                    slot: slot,
                    allVehicles: allVehicles,
                  ),
                ),
              if (assigned && slot.vehicleId != null)
                _actionButton(
                  key: Key('vehicle-remove-slot-${slot.id}'),
                  icon: Icons.link_off_outlined,
                  label: 'Remove Vehicle',
                  enabled: !isBusy,
                  onPressed: () => _removeVehicleAssociation(slot),
                ),
              if (assigned)
                _actionButton(
                  key: Key('unassign-slot-${slot.id}'),
                  icon: Icons.assignment_return_outlined,
                  label: 'Unassign Parking',
                  enabled: !isBusy,
                  onPressed: () => _unassignSlot(slot),
                ),
              _actionButton(
                key: Key('edit-slot-${slot.id}'),
                icon: Icons.edit_outlined,
                label: 'Edit Slot',
                enabled: !isBusy,
                onPressed: () => _showEditSlotDialog(slot),
              ),
              if (!assigned)
                _actionButton(
                  key: Key('delete-slot-${slot.id}'),
                  icon: Icons.delete_outline,
                  label: 'Delete Slot',
                  enabled: !isBusy,
                  danger: true,
                  onPressed: () => _deleteSlot(slot),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _slotMeta(ParkingSlotModel slot, String buildingName) {
    final unitLabel = slot.allocatedUnitLabel ??
        slot.allocatedFlatId ??
        (slot.isAssigned ? 'Not available' : '--');
    final vehicle = slot.vehicleNumber ??
        slot.vehicleId ??
        (slot.isAssigned ? 'Not associated' : '--');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _metaLine('Building', buildingName),
        SizedBox(height: 4.h),
        _metaLine('Flat / Unit', unitLabel),
        SizedBox(height: 4.h),
        _metaLine('Vehicle', vehicle),
      ],
    );
  }

  Widget _metaLine(String label, String value) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 74.w,
            child: Text(
              '$label:',
              style: TextStyle(
                fontSize: 12.sp,
                color: const Color(0xFF64748B),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 12.sp,
                color: const Color(0xFF0F172A),
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      );

  Widget _chip(String label, Color color) => Container(
        padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 5.h),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.sp,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      );

  Widget _actionButton({
    required Key key,
    required IconData icon,
    required String label,
    required bool enabled,
    required VoidCallback onPressed,
    bool danger = false,
  }) =>
      OutlinedButton.icon(
        key: key,
        onPressed: enabled ? onPressed : null,
        icon: Icon(icon, size: 16.w),
        label: Text(label),
        style: OutlinedButton.styleFrom(
          foregroundColor: danger ? const Color(0xFFB91C1C) : const Color(0xFF0E4778),
          side: BorderSide(
            color: danger ? const Color(0xFFFCA5A5) : const Color(0xFFBFDBFE),
          ),
          textStyle: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w600),
          padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 10.h),
        ),
      );

  Widget _buildVehiclesTab(List<VehicleModel> vehicles) {
    final query = _searchQuery.trim().toLowerCase();
    final filtered = vehicles.where((vehicle) {
      if (query.isEmpty) return true;
      return vehicle.vehicleNumber.toLowerCase().contains(query) ||
          vehicle.canonicalVehicleType.toLowerCase().contains(query);
    }).toList()
      ..sort((a, b) => a.vehicleNumber.compareTo(b.vehicleNumber));

    if (filtered.isEmpty) {
      return _buildEmptyState(
        icon: Icons.directions_car_outlined,
        label: 'No vehicles found',
      );
    }

    return ListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: filtered.length,
      itemBuilder: (context, index) {
        final vehicle = filtered[index];
        return Container(
          margin: EdgeInsets.only(bottom: 12.h),
          padding: EdgeInsets.all(12.w),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12.r),
            border: Border.all(color: const Color(0xFFE5E7EB), width: 1),
          ),
          child: Row(
            children: [
              Container(
                width: 46.w,
                height: 46.h,
                decoration: BoxDecoration(
                  color: const Color(0xFF0E4778).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8.r),
                ),
                child: Icon(
                  vehicle.canonicalVehicleType == 'Car'
                      ? Icons.directions_car_outlined
                      : Icons.two_wheeler_outlined,
                  color: const Color(0xFF0E4778),
                ),
              ),
              SizedBox(width: 10.w),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      vehicle.vehicleNumber,
                      style: TextStyle(
                        fontSize: 14.sp,
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFF111111),
                      ),
                    ),
                    SizedBox(height: 4.h),
                    Text(
                      '${vehicle.canonicalVehicleType} • ${vehicle.color.isEmpty ? 'No color' : vehicle.color}',
                      style: TextStyle(
                          fontSize: 12.sp, color: const Color(0xFF6B7280)),
                    ),
                  ],
                ),
              ),
              _chip(vehicle.canonicalVehicleType, const Color(0xFF0E4778)),
            ],
          ),
        );
      },
    );
  }

  Widget _buildViolationsTab(List<ParkingViolationModel> violations) {
    if (violations.isEmpty) {
      return _buildEmptyState(
        icon: Icons.check_circle_outline,
        label: 'No violations found',
      );
    }

    return ListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: violations.length,
      itemBuilder: (context, index) {
        final violation = violations[index];
        return Container(
          margin: EdgeInsets.only(bottom: 12.h),
          padding: EdgeInsets.all(12.w),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12.r),
            border: Border.all(color: const Color(0xFFE5E7EB), width: 1),
          ),
          child: Row(
            children: [
              Container(
                width: 46.w,
                height: 46.h,
                decoration: BoxDecoration(
                  color: const Color(0xFFEF4444).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8.r),
                ),
                child: Icon(
                  Icons.warning_amber_rounded,
                  color: const Color(0xFFEF4444),
                  size: 24.w,
                ),
              ),
              SizedBox(width: 10.w),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      violation.vehicleNumber,
                      style: TextStyle(
                        fontSize: 14.sp,
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFF111111),
                      ),
                    ),
                    SizedBox(height: 4.h),
                    Text(
                      '${violation.violationType} • ₹${violation.fineAmount.toStringAsFixed(0)}',
                      style: TextStyle(
                        fontSize: 12.sp,
                        color: const Color(0xFF6B7280),
                      ),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: () => _resolveViolation(violation.id),
                child: const Text('Resolve'),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildEmptyState({required IconData icon, required String label}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 30),
        child: Center(
          child: Column(
            children: [
              Icon(icon, size: 48.w, color: Colors.grey[300]),
              SizedBox(height: 12.h),
              Text(
                label,
                style: TextStyle(color: Colors.grey[600], fontSize: 14.sp),
              ),
            ],
          ),
        ),
      );

  List<ParkingSlotModel> _filterSlots({
    required List<ParkingSlotModel> slots,
    required Map<String, String> buildingNames,
  }) {
    final query = _searchQuery.trim().toLowerCase();
    return slots.where((slot) {
      if (_slotTypeFilter != 'All' && slot.canonicalSlotType != _slotTypeFilter) {
        return false;
      }
      if (_assignmentFilter == 'Assigned' && !slot.isAssigned) return false;
      if (_assignmentFilter == 'Unassigned' && slot.isAssigned) return false;
      if (_buildingFilter != 'All' && slot.buildingId != _buildingFilter) return false;

      if (query.isEmpty) return true;
      final buildingName = buildingNames[slot.buildingId] ?? slot.buildingId;
      final searchBlob = [
        slot.slotNumber,
        slot.canonicalSlotType,
        buildingName,
        slot.allocatedFlatId ?? '',
        slot.allocatedUnitLabel ?? '',
        slot.vehicleNumber ?? '',
        slot.vehicleId ?? '',
      ].join(' ').toLowerCase();
      return searchBlob.contains(query);
    }).toList()
      ..sort((a, b) => a.slotNumber.compareTo(b.slotNumber));
  }

  Map<String, int> _buildFlatAllocationCounts(List<ParkingSlotModel> slots) {
    final counts = <String, int>{};
    for (final slot in slots) {
      final flatId = slot.allocatedFlatId?.trim();
      if (flatId == null || flatId.isEmpty || !slot.isAssigned) continue;
      counts[flatId] = (counts[flatId] ?? 0) + 1;
    }
    return counts;
  }

  List<VehicleModel> _vehiclesForFlat(
    FlatModel flat,
    String slotCategory,
    List<VehicleModel> allVehicles,
  ) {
    bool matchesFlat(VehicleModel vehicle) {
      final values = <String>{
        if (vehicle.flatId != null) vehicle.flatId!.trim(),
        if (vehicle.unitId != null) vehicle.unitId!.trim(),
        if (vehicle.assignedFlatId != null) vehicle.assignedFlatId!.trim(),
        ...vehicle.authorizedFlatIds.map((value) => value.trim()),
        ...vehicle.authorizedUnitIds.map((value) => value.trim()),
        ...vehicle.authorizedFlats.map((value) => value.trim()),
        if (vehicle.userId.isNotEmpty) vehicle.userId.trim(),
      };
      return values.contains(flat.id) ||
          values.contains(flat.flatId) ||
          (flat.residentUserId != null &&
              values.contains(flat.residentUserId!.trim())) ||
          (flat.residentId != null && values.contains(flat.residentId!.trim()));
    }

    return allVehicles
        .where(
          (vehicle) =>
              vehicle.canonicalVehicleType == slotCategory && matchesFlat(vehicle),
        )
        .toList()
      ..sort((a, b) => a.vehicleNumber.compareTo(b.vehicleNumber));
  }

  Future<void> _showAssignModal({
    required ParkingSlotModel slot,
    required List<BuildingModel> buildings,
    required List<VehicleModel> allVehicles,
    required Map<String, int> flatAllocationCounts,
  }) async {
    final sameBuilding = buildings.where((b) => b.id == slot.buildingId).toList();
    final allowedBuildings = sameBuilding.isNotEmpty ? sameBuilding : buildings;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => ParkingAssignmentModal(
        slot: slot,
        buildings: allowedBuildings,
        flatsForBuilding: _flatsForBuildingStream,
        vehicles: allVehicles,
        flatAllocationCounts: flatAllocationCounts,
        onAssign: ({
          required String buildingId,
          required String flatId,
          String? vehicleId,
        }) async {
          await _runSlotAction(
            slot.id,
            action: () =>
                widget.allocateSlot?.call(
                  slotId: slot.id,
                  flatId: flatId,
                  vehicleId: vehicleId,
                ) ??
                _parkingService.allocateParkingSlotToFlat(
                  slotId: slot.id,
                  flatId: flatId,
                  vehicleId: vehicleId,
                ),
            successMessage: 'Parking assigned successfully.',
          );
        },
      ),
    );
  }

  Future<void> _showVehicleAssociationModal({
    required ParkingSlotModel slot,
    required List<VehicleModel> allVehicles,
  }) async {
    final assignedFlatId = slot.allocatedFlatId;
    if (assignedFlatId == null || assignedFlatId.trim().isEmpty) {
      _showError('Assigned flat details are unavailable for this slot.');
      return;
    }

    final buildingId = slot.buildingId;
    final flats = await _flatsForBuildingFromServer(buildingId);
    final flat = flats.where((item) => item.id == assignedFlatId).toList();
    if (flat.isEmpty) {
      _showError('Assigned flat could not be found.');
      return;
    }
    final eligibleVehicles = _vehiclesForFlat(
      flat.first,
      slot.canonicalSlotType,
      allVehicles,
    );

    String? selectedVehicleId = slot.vehicleId;
    bool saving = false;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, modalSetState) => Padding(
          padding: EdgeInsets.fromLTRB(
            20.w,
            20.h,
            20.w,
            MediaQuery.of(context).viewInsets.bottom + 18.h,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Vehicle Association',
                style: TextStyle(
                  fontSize: 18.sp,
                  fontWeight: FontWeight.w700,
                  color: const Color(0xFF111827),
                ),
              ),
              SizedBox(height: 8.h),
              Text(
                'Slot ${slot.slotNumber} • ${slot.canonicalSlotType}',
                style:
                    TextStyle(fontSize: 12.sp, color: const Color(0xFF64748B)),
              ),
              SizedBox(height: 14.h),
              DropdownButtonFormField<String?>(
                key: Key('parking-slot-vehicle-picker-${slot.id}'),
                initialValue: selectedVehicleId,
                decoration: const InputDecoration(
                  labelText: 'Vehicle',
                  border: OutlineInputBorder(),
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('No vehicle association'),
                  ),
                  ...eligibleVehicles.map(
                    (vehicle) => DropdownMenuItem<String?>(
                      value: vehicle.id,
                      child: Text(
                        '${vehicle.vehicleNumber} • ${vehicle.canonicalVehicleType}',
                      ),
                    ),
                  ),
                ],
                onChanged: saving
                    ? null
                    : (value) => modalSetState(() => selectedVehicleId = value),
              ),
              SizedBox(height: 14.h),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: saving ? null : () => Navigator.pop(context),
                      child: const Text('Cancel'),
                    ),
                  ),
                  SizedBox(width: 10.w),
                  Expanded(
                    child: FilledButton(
                      key: Key('parking-slot-vehicle-save-${slot.id}'),
                      onPressed: saving
                          ? null
                          : () async {
                              modalSetState(() => saving = true);
                              final success = await _runSlotAction(
                                slot.id,
                                action: () =>
                                    widget.setVehicleAssociation?.call(
                                      slotId: slot.id,
                                      vehicleId: selectedVehicleId,
                                    ) ??
                                    _parkingService
                                        .setParkingSlotVehicleAssociation(
                                      slotId: slot.id,
                                      vehicleId: selectedVehicleId,
                                    ),
                                successMessage:
                                    selectedVehicleId == null
                                        ? 'Vehicle association removed.'
                                        : 'Vehicle association updated.',
                              );
                              if (mounted && success) {
                                Navigator.pop(context);
                              }
                              if (mounted) modalSetState(() => saving = false);
                            },
                      child: saving
                          ? SizedBox(
                              width: 18.w,
                              height: 18.h,
                              child: const CircularProgressIndicator(
                                strokeWidth: 2,
                              ),
                            )
                          : const Text('Save'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showEditSlotDialog(ParkingSlotModel slot) async {
    final slotNumberController = TextEditingController(text: slot.slotNumber);
    final notesController = TextEditingController(text: slot.notes);
    String selectedCategory = slot.canonicalSlotType;
    bool saving = false;

    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, modalSetState) => AlertDialog(
          title: const Text('Edit Parking Slot'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  key: Key('edit-slot-number-${slot.id}'),
                  controller: slotNumberController,
                  decoration: const InputDecoration(
                    labelText: 'Slot number',
                    border: OutlineInputBorder(),
                  ),
                ),
                SizedBox(height: 12.h),
                DropdownButtonFormField<String>(
                  key: Key('edit-slot-category-${slot.id}'),
                  initialValue: selectedCategory,
                  items: const [
                    DropdownMenuItem(value: 'Car', child: Text('Car')),
                    DropdownMenuItem(
                      value: 'Two Wheeler',
                      child: Text('Two Wheeler'),
                    ),
                  ],
                  decoration: const InputDecoration(
                    labelText: 'Parking category',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: saving
                      ? null
                      : (value) {
                          if (value == null) return;
                          modalSetState(() => selectedCategory = value);
                        },
                ),
                SizedBox(height: 12.h),
                TextField(
                  key: Key('edit-slot-notes-${slot.id}'),
                  controller: notesController,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Notes',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: saving
                  ? null
                  : () async {
                      modalSetState(() => saving = true);
                      final success = await _runSlotAction(
                        slot.id,
                        action: () =>
                            widget.updateSlotMetadata?.call(
                              slot.id,
                              slotNumber: slotNumberController.text.trim(),
                              slotType: selectedCategory,
                              notes: notesController.text.trim(),
                            ) ??
                            _parkingService.updateParkingSlot(
                              slot.id,
                              slotNumber: slotNumberController.text.trim(),
                              slotType: selectedCategory,
                              notes: notesController.text.trim(),
                            ),
                        successMessage: 'Parking slot updated.',
                      );
                      if (mounted && success) Navigator.pop(context);
                      if (mounted) modalSetState(() => saving = false);
                    },
              child: saving
                  ? SizedBox(
                      width: 18.w,
                      height: 18.h,
                      child: const CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _deleteSlot(ParkingSlotModel slot) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete parking slot?'),
        content: Text(
          'Slot ${slot.slotNumber} will be deleted permanently. Assigned slots must be unassigned first.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _runSlotAction(
      slot.id,
      action: () =>
          widget.deleteSlot?.call(slot.id) ??
          _parkingService.deleteParkingSlot(slot.id),
      successMessage: 'Parking slot deleted.',
    );
  }

  Future<void> _unassignSlot(ParkingSlotModel slot) async {
    await _runSlotAction(
      slot.id,
      action: () =>
          widget.unallocateSlot?.call(slot.id) ??
          _parkingService.unallocateParkingSlot(slot.id),
      successMessage: 'Parking unassigned successfully.',
    );
  }

  Future<void> _removeVehicleAssociation(ParkingSlotModel slot) async {
    await _runSlotAction(
      slot.id,
      action: () =>
          widget.setVehicleAssociation?.call(
            slotId: slot.id,
            vehicleId: null,
          ) ??
          _parkingService.setParkingSlotVehicleAssociation(
            slotId: slot.id,
            vehicleId: null,
          ),
      successMessage: 'Vehicle association removed.',
    );
  }

  void _showAllocationDetails(ParkingSlotModel slot, String buildingName) {
    final unitLabel =
        slot.allocatedUnitLabel ?? slot.allocatedFlatId ?? 'Not available';
    final vehicleLabel = slot.vehicleNumber ?? 'Not associated';
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Allocation Details'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _dialogLine('Slot', slot.slotNumber),
            _dialogLine('Category', slot.canonicalSlotType),
            _dialogLine('Status', slot.isAssigned ? 'Assigned' : 'Unassigned'),
            _dialogLine('Building', buildingName),
            _dialogLine('Flat / Unit', unitLabel),
            _dialogLine('Vehicle', vehicleLabel),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _dialogLine(String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 84,
              child: Text(
                '$label:',
                style: const TextStyle(
                  color: Color(0xFF64748B),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Expanded(child: Text(value)),
          ],
        ),
      );

  void _showAddParkingSlotModal() {
    AddParkingSlotModal.show(
      context,
      onSlotAdded: () => setState(() {}),
    );
  }

  Future<bool> _runSlotAction(
    String slotId, {
    required Future<dynamic> Function() action,
    String? successMessage,
  }) async {
    if (_busySlotIds.contains(slotId)) return false;
    setState(() => _busySlotIds.add(slotId));
    try {
      await action();
      if (mounted && successMessage != null && successMessage.isNotEmpty) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(successMessage)));
      }
      return true;
    } catch (error) {
      _showError(_friendlyError(error));
      return false;
    } finally {
      if (mounted) {
        setState(() => _busySlotIds.remove(slotId));
      }
    }
  }

  Future<void> _resolveViolation(String violationId) async {
    try {
      await (widget.resolveViolationAction?.call(violationId) ??
          _parkingService.resolveViolation(violationId));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Violation resolved')),
        );
      }
    } catch (error) {
      _showError(_friendlyError(error));
    }
  }

  String _friendlyError(Object error) {
    final raw = error.toString();
    final exceptionMatch = RegExp(r'Exception:\s*(.*)$').firstMatch(raw);
    final text = exceptionMatch?.group(1)?.trim() ?? raw.trim();
    final colonIndex = text.indexOf(': ');
    if (text.startsWith('Failed to ') && colonIndex > -1) {
      return text.substring(colonIndex + 2).trim();
    }
    return text;
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: const Color(0xFFB91C1C)),
    );
  }
}

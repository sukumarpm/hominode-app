import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import '../services/resident_parking_service.dart';
import 'parking_slot_illustrations.dart';

class ResidentMyParkingTab extends StatefulWidget {
  const ResidentMyParkingTab({
    required this.onManageVehicles,
    this.parkingService,
    this.contextStream,
    this.slotsStreamBuilder,
    this.vehicleLoader,
    this.associateVehicle,
    super.key,
  });

  final VoidCallback onManageVehicles;
  final ResidentParkingService? parkingService;
  final Stream<ResidentParkingContext>? contextStream;
  final Stream<List<ResidentParkingSlotModel>> Function(
    ResidentParkingContext context,
  )?
  slotsStreamBuilder;

  final Future<List<Map<String, dynamic>>> Function(
    ResidentParkingContext,
    ResidentParkingSlotModel,
    List<ResidentParkingSlotModel>,
  )?
  vehicleLoader;
  final Future<void> Function(String, String?)? associateVehicle;

  @override
  State<ResidentMyParkingTab> createState() => _ResidentMyParkingTabState();
}

class _ResidentMyParkingTabState extends State<ResidentMyParkingTab> {
  late final ResidentParkingService _parkingService =
      widget.parkingService ?? ResidentParkingService();
  int _refreshToken = 0;

  Stream<ResidentParkingContext> _contextStream() =>
      widget.contextStream ?? _parkingService.watchAuthorizedContext();

  Stream<List<ResidentParkingSlotModel>> _slotsStreamFor(
    ResidentParkingContext context,
  ) =>
      widget.slotsStreamBuilder?.call(context) ??
      _parkingService.watchAllocatedSlots(
        communityId: context.communityId,
        flatId: context.flatId,
      );

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<ResidentParkingContext>(
      key: ValueKey('resident-parking-context-$_refreshToken'),
      stream: _contextStream(),
      builder: (context, contextSnapshot) {
        if (contextSnapshot.connectionState == ConnectionState.waiting &&
            !contextSnapshot.hasData) {
          return _buildLoadingState();
        }
        if (contextSnapshot.hasError) {
          return _buildErrorState(
            title: 'unable_to_load_parking_details'.tr(),
            subtitle: 'unable_to_retrieve_parking_information_retry'.tr(),
          );
        }
        final parkingContext = contextSnapshot.data;
        if (parkingContext == null) {
          return _buildErrorState(
            title: 'unable_to_load_parking_details'.tr(),
            subtitle: 'unable_to_retrieve_parking_information_retry'.tr(),
          );
        }
        return StreamBuilder<List<ResidentParkingSlotModel>>(
          key: ValueKey(
            'resident-parking-slots-${parkingContext.flatId}-$_refreshToken',
          ),
          stream: _slotsStreamFor(parkingContext),
          builder: (context, slotsSnapshot) {
            if (slotsSnapshot.connectionState == ConnectionState.waiting &&
                !slotsSnapshot.hasData) {
              return _buildLoadingState();
            }
            if (slotsSnapshot.hasError) {
              return _buildErrorState(
                title: 'unable_to_load_parking_details'.tr(),
                subtitle: 'unable_to_retrieve_parking_information_retry'.tr(),
              );
            }
            final slots =
                slotsSnapshot.data ?? const <ResidentParkingSlotModel>[];
            return _buildParkingDetails(
              parkingContext: parkingContext,
              slots: slots,
            );
          },
        );
      },
    );
  }

  Widget _buildLoadingState() => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 26.w,
          height: 26.h,
          child: const CircularProgressIndicator(strokeWidth: 2.5),
        ),
        SizedBox(height: 12.h),
        Text(
          'loading_parking_details'.tr(),
          style: TextStyle(
            fontSize: 14.sp,
            fontWeight: FontWeight.w500,
            color: const Color(0xFF475569),
          ),
        ),
      ],
    ),
  );

  Widget _buildErrorState({required String title, required String subtitle}) =>
      Center(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 20.w),
          child: Container(
            width: double.infinity,
            padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 18.h),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.96),
              borderRadius: BorderRadius.circular(16.r),
              border: Border.all(color: const Color(0xFFFECACA)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.error_outline_rounded,
                  size: 28.w,
                  color: const Color(0xFFDC2626),
                ),
                SizedBox(height: 10.h),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 16.sp,
                    fontWeight: FontWeight.w700,
                    color: const Color(0xFF111827),
                  ),
                ),
                SizedBox(height: 6.h),
                Text(
                  subtitle,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13.sp,
                    color: const Color(0xFF6B7280),
                    height: 1.4,
                  ),
                ),
                SizedBox(height: 12.h),
                OutlinedButton.icon(
                  onPressed: () => setState(() => _refreshToken++),
                  icon: const Icon(Icons.refresh),
                  label: Text('retry'.tr()),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _buildParkingDetails({
    required ResidentParkingContext parkingContext,
    required List<ResidentParkingSlotModel> slots,
  }) {
    final associatedVehicles = slots
        .where((slot) => slot.hasAssociatedVehicle)
        .length;
    return ListView(
      key: const ValueKey('resident-my-parking-list'),
      padding: EdgeInsets.fromLTRB(20.w, 6.h, 20.w, 24.h),
      children: [
        _buildHeader(parkingContext),
        SizedBox(height: 14.h),
        _buildSummaryCards(
          allocatedSlots: slots.length,
          associatedVehicles: associatedVehicles,
        ),
        SizedBox(height: 16.h),
        if (slots.isEmpty)
          _buildEmptyState(parkingContext)
        else
          ...slots.map(
            (slot) => _buildParkingSlotCard(parkingContext, slot, slots),
          ),
        SizedBox(height: 14.h),
        _buildManageVehiclesAction(),
        SizedBox(height: 12.h),
        _buildAdminInfoMessage(),
      ],
    );
  }

  Widget _buildHeader(ResidentParkingContext parkingContext) => Container(
    key: const Key('resident-my-parking-header'),
    padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 14.h),
    decoration: BoxDecoration(
      color: const Color(0xFF0E4778),
      borderRadius: BorderRadius.circular(16.r),
    ),
    child: Row(
      children: [
        Container(
          width: 42.w,
          height: 42.h,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(12.r),
          ),
          child: Icon(
            Icons.local_parking_rounded,
            color: Colors.white,
            size: 22.w,
          ),
        ),
        SizedBox(width: 12.w),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'my_parking'.tr(),
                style: TextStyle(
                  fontSize: 17.sp,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
              SizedBox(height: 2.h),
              Text(
                '${parkingContext.buildingLabel} • ${parkingContext.flatLabel}',
                style: TextStyle(
                  fontSize: 13.sp,
                  color: Colors.white.withValues(alpha: 0.92),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _buildSummaryCards({
    required int allocatedSlots,
    required int associatedVehicles,
  }) => Row(
    children: [
      Expanded(
        child: _buildSummaryCard(
          title: 'allocated_slots'.tr(),
          value: allocatedSlots.toString(),
          valueColor: const Color(0xFF0F172A),
        ),
      ),
      SizedBox(width: 10.w),
      Expanded(
        child: _buildSummaryCard(
          title: 'associated_vehicles'.tr(),
          value: associatedVehicles.toString(),
          valueColor: const Color(0xFF15803D),
        ),
      ),
    ],
  );

  Widget _buildSummaryCard({
    required String title,
    required String value,
    required Color valueColor,
  }) => Container(
    key: Key('resident-summary-$title'),
    padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 12.h),
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: 0.96),
      borderRadius: BorderRadius.circular(14.r),
      border: Border.all(color: const Color(0xFFE2E8F0)),
      boxShadow: [
        BoxShadow(
          color: const Color(0xFF0F172A).withValues(alpha: 0.03),
          blurRadius: 10,
          offset: const Offset(0, 3),
        ),
      ],
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: 12.sp,
            color: const Color(0xFF64748B),
            fontWeight: FontWeight.w600,
          ),
        ),
        SizedBox(height: 6.h),
        Text(
          value,
          style: TextStyle(
            fontSize: 27.sp,
            fontWeight: FontWeight.w800,
            color: valueColor,
            height: 1,
          ),
        ),
      ],
    ),
  );

  Widget _buildEmptyState(ResidentParkingContext parkingContext) => Container(
    key: const Key('resident-no-parking-state'),
    padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 18.h),
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: 0.96),
      borderRadius: BorderRadius.circular(16.r),
      border: Border.all(color: const Color(0xFFE2E8F0)),
    ),
    child: Column(
      children: [
        SizedBox(
          width: 120.w,
          child: const ParkingSlotIllustration(
            type: ParkingIllustrationType.empty,
          ),
        ),
        SizedBox(height: 10.h),
        Text(
          'no_parking_allocation_title'.tr(),
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 18.sp,
            fontWeight: FontWeight.w700,
            color: const Color(0xFF0F172A),
          ),
        ),
        SizedBox(height: 6.h),
        Text(
          'no_parking_slots_assigned_message'.tr(
            namedArgs: {'flatLabel': parkingContext.flatLabel},
          ),
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13.sp,
            color: const Color(0xFF475569),
            height: 1.5,
          ),
        ),
      ],
    ),
  );

  Widget _buildParkingSlotCard(
    ResidentParkingContext parkingContext,
    ResidentParkingSlotModel slot,
    List<ResidentParkingSlotModel> slots,
  ) {
    final flatLabel = slot.allocatedUnitLabel?.trim().isNotEmpty == true
        ? slot.allocatedUnitLabel!.trim()
        : parkingContext.flatLabel;
    final buildingLabel = parkingContext.buildingLabel;
    final vehicleNumber = slot.vehicleNumber?.trim().isNotEmpty == true
        ? slot.vehicleNumber!.trim()
        : null;

    return Container(
      key: Key('resident-parking-slot-${slot.id}'),
      margin: EdgeInsets.only(bottom: 12.h),
      padding: EdgeInsets.all(14.w),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.97),
        borderRadius: BorderRadius.circular(16.r),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 72.w,
            child: ParkingSlotIllustration(
              type: slot.isAssigned
                  ? (slot.canonicalSlotType == 'Car'
                        ? ParkingIllustrationType.car
                        : ParkingIllustrationType.twoWheeler)
                  : ParkingIllustrationType.empty,
            ),
          ),
          SizedBox(width: 12.w),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8.w,
                  runSpacing: 6.h,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      slot.slotNumber,
                      style: TextStyle(
                        fontSize: 18.sp,
                        fontWeight: FontWeight.w700,
                        color: const Color(0xFF0F172A),
                      ),
                    ),
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: 8.w,
                        vertical: 3.h,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF15803D),
                        borderRadius: BorderRadius.circular(999.r),
                      ),
                      child: Text(
                        'assigned'.tr(),
                        style: TextStyle(
                          fontSize: 10.sp,
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: 4.h),
                Text(
                  slot.canonicalSlotType == 'Car'
                      ? 'parking_category_car'.tr()
                      : 'parking_category_two_wheeler'.tr(),
                  style: TextStyle(
                    fontSize: 13.sp,
                    color: const Color(0xFF1E293B),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SizedBox(height: 4.h),
                Text(
                  '$buildingLabel • $flatLabel',
                  style: TextStyle(
                    fontSize: 12.sp,
                    color: const Color(0xFF64748B),
                  ),
                ),
                SizedBox(height: 6.h),
                Text(
                  '${'associated_vehicle'.tr()}\n${vehicleNumber ?? 'not_associated'.tr()}',
                  style: TextStyle(
                    fontSize: 13.sp,
                    color: const Color(0xFF1F2937),
                    height: 1.4,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: _associationBusy
                          ? null
                          : () => _chooseVehicle(parkingContext, slot, slots),
                      child: Text(
                        slot.hasAssociatedVehicle
                            ? 'Change Vehicle'
                            : 'Associate Vehicle',
                      ),
                    ),
                    if (slot.hasAssociatedVehicle)
                      TextButton(
                        onPressed: _associationBusy
                            ? null
                            : () => _confirmRemoveAssociation(slot.id),
                        child: const Text('Remove Association'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  bool _associationBusy = false;
  Future<void> _confirmRemoveAssociation(String slotId) async {
    if (_associationBusy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove vehicle association?'),
        content: const Text(
          'This will remove the vehicle association from this parking slot. '
          'The parking slot will remain allocated to your flat.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _saveAssociation(slotId, null);
  }

  Future<void> _saveAssociation(String slotId, String? vehicleId) async {
    if (_associationBusy) return;
    setState(() => _associationBusy = true);
    try {
      await (widget.associateVehicle ?? _parkingService.setVehicleAssociation)(
        slotId,
        vehicleId,
      );
      if (mounted) setState(() => _refreshToken++);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    } finally {
      if (mounted) setState(() => _associationBusy = false);
    }
  }

  Future<void> _chooseVehicle(
    ResidentParkingContext c,
    ResidentParkingSlotModel slot,
    List<ResidentParkingSlotModel> slots,
  ) async {
    if (_associationBusy) return;
    setState(() => _associationBusy = true);
    try {
      final choices =
          await (widget.vehicleLoader ?? _parkingService.eligibleVehicles)(
            c,
            slot,
            slots,
          );
      if (!mounted) return;
      String? selected;
      bool saving = false;
      String error = '';
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, update) => PopScope(
            canPop: !saving,
            child: AlertDialog(
              title: const Text('Associate Vehicle'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (choices.isEmpty)
                    const Text(
                      'No eligible registered vehicles. Register a compatible vehicle using Manage My Vehicles.',
                    ),
                  if (choices.isNotEmpty)
                    DropdownButton<String>(
                      isExpanded: true,
                      hint: const Text('Select a registered vehicle'),
                      value: selected,
                      items: choices
                          .map(
                            (v) => DropdownMenuItem(
                              value: v['id'] as String,
                              child: Text(
                                (v['vehicleNumber'] ??
                                        v['plateNumber'] ??
                                        v['registrationNumber'] ??
                                        v['id'])
                                    .toString(),
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: saving
                          ? null
                          : (v) => update(() => selected = v),
                    ),
                  if (error.isNotEmpty) Text(error),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.pop(dialogContext),
                  child: const Text('Cancel'),
                ),
                if (choices.isEmpty)
                  TextButton(
                    onPressed: () {
                      Navigator.pop(dialogContext);
                      widget.onManageVehicles();
                    },
                    child: const Text('Manage My Vehicles'),
                  ),
                if (choices.isNotEmpty)
                  FilledButton(
                    onPressed: saving || selected == null
                        ? null
                        : () async {
                            update(() => saving = true);
                            try {
                              await (widget.associateVehicle ??
                                  _parkingService.setVehicleAssociation)(
                                slot.id,
                                selected,
                              );
                              if (dialogContext.mounted) {
                                Navigator.pop(dialogContext);
                              }
                              if (mounted) setState(() => _refreshToken++);
                            } catch (e) {
                              update(() {
                                saving = false;
                                error = '$e';
                              });
                            }
                          },
                    child: Text(saving ? 'Saving…' : 'Save'),
                  ),
              ],
            ),
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    } finally {
      if (mounted) setState(() => _associationBusy = false);
    }
  }

  Widget _buildManageVehiclesAction() => Material(
    color: Colors.white.withValues(alpha: 0.97),
    borderRadius: BorderRadius.circular(14.r),
    child: InkWell(
      key: const Key('resident-manage-my-vehicles'),
      borderRadius: BorderRadius.circular(14.r),
      onTap: widget.onManageVehicles,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 14.h),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14.r),
          border: Border.all(color: const Color(0xFFDCE6F2)),
        ),
        child: Row(
          children: [
            Icon(
              Icons.directions_car_filled_rounded,
              color: const Color(0xFF0E4778),
              size: 20.w,
            ),
            SizedBox(width: 10.w),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'manage_my_vehicles'.tr(),
                    style: TextStyle(
                      fontSize: 14.sp,
                      fontWeight: FontWeight.w700,
                      color: const Color(0xFF0F172A),
                    ),
                  ),
                  SizedBox(height: 2.h),
                  Text(
                    'register_or_manage_vehicles'.tr(),
                    style: TextStyle(
                      fontSize: 12.sp,
                      color: const Color(0xFF64748B),
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              size: 22.w,
              color: const Color(0xFF475569),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _buildAdminInfoMessage() => Container(
    key: const Key('resident-parking-admin-info'),
    padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 12.h),
    decoration: BoxDecoration(
      color: const Color(0xFFEFF6FF),
      borderRadius: BorderRadius.circular(12.r),
      border: Border.all(color: const Color(0xFFBFDBFE)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info_outline, size: 18.w, color: const Color(0xFF1D4ED8)),
        SizedBox(width: 8.w),
        Expanded(
          child: Text(
            'parking_allocations_managed_by_community_admin'.tr(),
            style: TextStyle(
              fontSize: 12.sp,
              color: const Color(0xFF1E3A8A),
              height: 1.45,
            ),
          ),
        ),
      ],
    ),
  );
}

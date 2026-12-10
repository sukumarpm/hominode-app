import '../widgets/resident_facility_booking_actions.dart';
import 'my_bookings_screen.dart';
import 'package:flutter/material.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:provider/provider.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:hominode_entitlements/hominode_entitlements.dart';

import '../services/subscription_entitlement_service.dart';
import '../services/tenant_resolution_service.dart';

import '../modals/booking_modal.dart';
import '../models/amenity.dart';
import '../models/booking.dart';
import '../services/booking_firestore_service.dart';
import '../widgets/facility_information.dart';
import '../widgets/resident_visitor_page_background.dart';

class AmenitiesBookingScreen extends StatefulWidget {
  const AmenitiesBookingScreen({
    super.key,
    this.bookingService,
    this.entitlementLoader,
  });
  final BookingFirestoreService? bookingService;
  final Future<HominodeEntitlement?> Function(String communityId)?
  entitlementLoader;

  @override
  State<AmenitiesBookingScreen> createState() => _AmenitiesBookingScreenState();
}

class _AmenitiesBookingScreenState extends State<AmenitiesBookingScreen> {
  late final _bookingService =
      widget.bookingService ?? BookingFirestoreService();
  late final _amenitiesStream = _bookingService.streamAmenitiesRealtime();
  String? _openingAmenityId;

  Future<void> _handleCancelBooking(BookingModel booking) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('cancel_booking'.tr()),
        content: Text(
          'cancel_booking_confirmation'.tr(
            namedArgs: {'name': booking.amenityName},
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text('no'.tr()),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(
              foregroundColor: const Color(0xFFFF5757),
            ),
            child: Text('yes_cancel'.tr()),
          ),
        ],
      ),
    );

    if (confirmed == true && booking.id != null) {
      try {
        final result = await _bookingService.cancelBooking(booking.id!);
        if (result.success && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('booking_cancelled_successfully'.tr()),
              backgroundColor: Colors.green,
            ),
          );
        } else if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(result.message ?? 'failed_to_cancel_booking'.tr()),
              backgroundColor: Colors.red,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'operation_error'.tr(namedArgs: {'error': e.toString()}),
              ),
              backgroundColor: Colors.red,
            ),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: const Color(0xFFF7F9FD),
        appBar: AppBar(
          title: Text('amenities_booking'.tr()),
          backgroundColor: Colors.white.withValues(alpha: .82),
          foregroundColor: const Color(0xFF0E2247),
          elevation: 0,
          surfaceTintColor: Colors.transparent,
        ),
        body: ResidentVisitorPageBackground(
          // The Scaffold AppBar already accounts for the status bar/notch.
          // Applying the top safe inset again creates a large blank band.
          child: SafeArea(
            top: false,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final tabletLayout = constraints.maxWidth >= 600;
                final pagePadding = tabletLayout ? 24.0 : 20.w;
                return Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1120),
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: EdgeInsets.fromLTRB(
                              pagePadding,
                              12,
                              pagePadding,
                              16,
                            ),
                            child: Card(
                              color: Colors.white,
                              child: ListTile(
                                leading: const Icon(
                                  Icons.book_online_outlined,
                                  color: Color(0xFF0E4778),
                                ),
                                title: Text(
                                  'my_bookings'.tr(),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                subtitle: const Text(
                                  'View and manage your reservations',
                                ),
                                trailing: const Icon(Icons.chevron_right),
                                onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => const MyBookingsScreen(),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          // Available Amenities Section
                          SizedBox(height: 8.h),
                          Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: pagePadding,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'available_amenities'.tr(),
                                  style: TextStyle(
                                    fontSize: tabletLayout ? 20 : 20.sp,
                                    fontWeight: FontWeight.w800,
                                    color: const Color(0xFF0E2247),
                                  ),
                                ),
                                SizedBox(height: 4.h),
                                Text(
                                  'explore_facility_booking_options'.tr(),
                                  style: TextStyle(
                                    fontSize: tabletLayout ? 12.5 : 12.5.sp,
                                    color: const Color(0xFF667792),
                                    height: 1.35,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          SizedBox(height: 14.h),
                          Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: pagePadding,
                            ),
                            child: _buildAmenitiesStream(
                              tabletLayout: tabletLayout,
                            ),
                          ),

                          // My Bookings Section
                          SizedBox(height: 32.h),
                          Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: pagePadding,
                            ),
                            child: Text(
                              'my_bookings'.tr(),
                              style: TextStyle(
                                fontSize: tabletLayout ? 18 : 18.sp,
                                fontWeight: FontWeight.w700,
                                color: Colors.black,
                              ),
                            ),
                          ),
                          SizedBox(height: 16.h),
                          Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: pagePadding,
                            ),
                            child: _buildBookingsStream(),
                          ),
                          SizedBox(height: 20.h),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAmenitiesStream({required bool tabletLayout}) {
    return StreamBuilder<List<AmenityModel>>(
      stream: _amenitiesStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Container(
            width: double.infinity,
            padding: EdgeInsets.symmetric(vertical: 34.h),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18.r),
              border: Border.all(color: const Color(0xFFE7EDF5)),
            ),
            child: const Center(child: CircularProgressIndicator()),
          );
        }

        if (snapshot.hasError) {
          return Container(
            width: double.infinity,
            padding: EdgeInsets.all(22.w),
            decoration: BoxDecoration(
              color: const Color(0xFFFFF5F5),
              borderRadius: BorderRadius.circular(18.r),
              border: Border.all(color: const Color(0xFFFED7D7)),
            ),
            child: Column(
              children: [
                Icon(
                  Icons.error_outline_rounded,
                  size: 36.w,
                  color: const Color(0xFFDC3C3C),
                ),
                SizedBox(height: 10.h),
                Text(
                  'unable_to_load_amenities'.tr(),
                  style: TextStyle(
                    fontSize: 15.sp,
                    fontWeight: FontWeight.w700,
                    color: const Color(0xFF7F1D1D),
                  ),
                ),
                SizedBox(height: 4.h),
                Text(
                  snapshot.error.toString(),
                  style: TextStyle(
                    fontSize: 12.sp,
                    color: const Color(0xFF9B5555),
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          );
        }

        final amenities = snapshot.data ?? const <AmenityModel>[];
        if (amenities.isEmpty) {
          return Container(
            width: double.infinity,
            padding: EdgeInsets.symmetric(horizontal: 24.w, vertical: 30.h),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18.r),
              border: Border.all(color: const Color(0xFFE7EDF5)),
            ),
            child: Column(
              children: [
                Container(
                  width: 54.w,
                  height: 54.w,
                  decoration: const BoxDecoration(
                    color: Color(0xFFEAF2FF),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.apartment_rounded,
                    size: 28.w,
                    color: const Color(0xFF24364B),
                  ),
                ),
                SizedBox(height: 12.h),
                Text(
                  'no_amenities_available'.tr(),
                  style: TextStyle(
                    fontSize: 15.sp,
                    fontWeight: FontWeight.w700,
                    color: const Color(0xFF0E2247),
                  ),
                ),
                SizedBox(height: 4.h),
                Text(
                  'community_facilities_empty'.tr(),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5.sp,
                    height: 1.4,
                    color: const Color(0xFF667792),
                  ),
                ),
              ],
            ),
          );
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final columns = tabletLayout && constraints.maxWidth >= 520 ? 2 : 1;
            final spacing = tabletLayout ? 20.0 : 14.h;

            Widget card(AmenityModel amenity) => AmenityCard(
              amenity: amenity,
              tabletLayout: columns == 2,
              isLoading: _openingAmenityId == amenity.id,
              onTap: _openingAmenityId == null ? () => _handleAmenityTap(amenity) : null,
            );

            // Size each row from its content, including larger text/locales.
            // Equal row heights align the actions without a fixed aspect ratio.
            return Column(
              children: [
                for (
                  var index = 0;
                  index < amenities.length;
                  index += columns
                ) ...[
                  if (index > 0) SizedBox(height: spacing),
                  if (columns == 1)
                    SizedBox(
                      width: double.infinity,
                      child: card(amenities[index]),
                    )
                  else
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: card(amenities[index])),
                          SizedBox(width: spacing),
                          Expanded(
                            child: index + 1 < amenities.length
                                ? card(amenities[index + 1])
                                : const SizedBox(),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildBookingsStream() {
    return StreamBuilder<List<BookingModel>>(
      stream: _bookingService.streamMyBookingsRealtime(),
      builder: (context, snapshot) {
        // Loading state
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Center(
            child: Padding(
              padding: EdgeInsets.all(32.w),
              child: CircularProgressIndicator(),
            ),
          );
        }

        // Error state
        if (snapshot.hasError) {
          return Center(
            child: Padding(
              padding: EdgeInsets.all(32.w),
              child: Column(
                children: [
                  Icon(
                    Icons.error_outline,
                    size: 48.w,
                    color: Color(0xFFFF5757),
                  ),
                  SizedBox(height: 16.h),
                  Text(
                    'error_loading_bookings'.tr(),
                    style: TextStyle(
                      fontSize: 16.sp,
                      fontWeight: FontWeight.w600,
                      color: Colors.black,
                    ),
                  ),
                  SizedBox(height: 8.h),
                  Text(
                    snapshot.error.toString(),
                    style: TextStyle(fontSize: 14.sp, color: Color(0xFF9CA3AF)),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          );
        }

        // Empty state
        if (!snapshot.hasData || snapshot.data!.isEmpty) {
          return Container(
            width: double.infinity,
            padding: EdgeInsets.symmetric(horizontal: 20.w, vertical: 22.h),
            decoration: BoxDecoration(
              color: const Color(0xFFF3F7FD),
              borderRadius: BorderRadius.circular(18.r),
              border: Border.all(color: const Color(0xFFE2EAF5)),
            ),
            child: Row(
              children: [
                Container(
                  width: 48.w,
                  height: 48.w,
                  decoration: const BoxDecoration(
                    color: Color(0xFFE3EDFB),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.calendar_month_outlined,
                    size: 24.w,
                    color: const Color(0xFF24364B),
                  ),
                ),
                SizedBox(width: 14.w),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'no_bookings_yet'.tr(),
                        style: TextStyle(
                          fontSize: 14.5.sp,
                          fontWeight: FontWeight.w700,
                          color: const Color(0xFF0E2247),
                        ),
                      ),
                      SizedBox(height: 3.h),
                      Text(
                        'upcoming_bookings_empty'.tr(),
                        style: TextStyle(
                          fontSize: 12.sp,
                          color: const Color(0xFF667792),
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }

        // Data state
        final bookings = snapshot.data!;
        return Column(
          children: bookings.map((booking) {
            return Padding(
              padding: EdgeInsets.only(bottom: 16.h),
              child: BookingCard(
                booking: booking,
                onCancel: () => _handleCancelBooking(booking),
              ),
            );
          }).toList(),
        );
      },
    );
  }

  Future<void> _handleAmenityTap(AmenityModel amenity) async {
    final tenantResolution = context.read<TenantResolutionService>();
    final communityId = tenantResolution.communityId;

    if (communityId == null || communityId.trim().isEmpty) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('community_resolution_retry'.tr())),
      );
      return;
    }

    if (_openingAmenityId != null) return;
    setState(() => _openingAmenityId = amenity.id);
    try {
      await _openAmenity(amenity, communityId);
    } finally {
      if (mounted) setState(() => _openingAmenityId = null);
    }
  }

  Future<void> _openAmenity(AmenityModel amenity, String communityId) async {
    try {
      final entitlement = widget.entitlementLoader != null
          ? await widget.entitlementLoader!(communityId)
          : await ResidentSubscriptionEntitlementService().getEntitlement(
              communityId,
            );

      if (!mounted) return;

      final canBook = entitlement?.canUseFeature('facilityBooking') == true;

      if (!canBook) {
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text('facility_booking_unavailable'.tr()),
            content: Text('facility_booking_restricted'.tr()),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: Text('ok'.tr()),
              ),
            ],
          ),
        );
        return;
      }
    } on FirebaseFunctionsException catch (error, stackTrace) {
      _logFacilityEntitlementFailure(error, stackTrace);
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _isMissingCommunitySubscription(error)
                ? 'facility_subscription_not_configured'.tr()
                : 'facility_booking_verification_error'.tr(),
          ),
        ),
      );
      return;
    } catch (error, stackTrace) {
      _logFacilityEntitlementFailure(error, stackTrace);
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('facility_booking_verification_error'.tr())),
      );
      return;
    }

    final amenityLegacy = Amenity(
      id: amenity.id,
      communityId: amenity.communityId,
      name: amenity.name,
      price: amenity.priceDisplay,
      isAvailable: amenity.isAvailable,
      iconName: amenity.iconName ?? 'apartment',
      backgroundColor: '#E6EBF0',
      iconColor: '#24364B',
    );

    await BookingModal.show(context, amenityLegacy);
  }

  bool _isMissingCommunitySubscription(FirebaseFunctionsException error) =>
      error.code == 'failed-precondition' &&
      error.message?.trim() == 'This community does not have a subscription.';

  void _logFacilityEntitlementFailure(Object error, StackTrace stackTrace) {
    if (!kDebugMode) return;

    var projectId = 'unavailable';
    try {
      if (Firebase.apps.isNotEmpty) {
        projectId = Firebase.app().options.projectId;
      }
    } catch (_) {
      // Diagnostics must not interfere with the existing fail-closed UI.
    }

    var authenticatedUserExists = false;
    try {
      authenticatedUserExists = FirebaseAuth.instance.currentUser != null;
    } catch (_) {
      // Firebase may not be initialized in local widget tests.
    }

    const callableName = 'getCurrentCommunityEntitlement';
    const functionsRegion = 'asia-southeast1';
    final contextDetails =
        'callable=$callableName region=$functionsRegion '
        'projectId=$projectId authenticatedUserExists=$authenticatedUserExists';

    if (error is FirebaseFunctionsException) {
      debugPrint(
        '[Facility entitlement] $contextDetails '
        'code=${error.code} message=${error.message ?? ''}',
      );
      return;
    }

    debugPrint(
      '[Facility entitlement] Unexpected exception; $contextDetails '
      'type=${error.runtimeType} error=$error',
    );
    debugPrintStack(
      stackTrace: stackTrace,
      label: '[Facility entitlement] stack trace',
    );
  }
}

// ============================================
// AMENITY CARD WIDGET
// ============================================

class AmenityCard extends StatelessWidget {
  final AmenityModel amenity;
  final VoidCallback? onTap;
  final bool tabletLayout;
  final bool isLoading;

  const AmenityCard({
    super.key,
    required this.amenity,
    this.onTap,
    this.tabletLayout = false,
    this.isLoading = false,
  });

  // A tablet card occupies one column, so full-screen scaling would inflate its
  // contents. Keep the existing ScreenUtil sizes for single-column phone cards.
  double _width(double value) => tabletLayout ? value : value.w;
  double _height(double value) => tabletLayout ? value : value.h;
  double _radius(double value) => tabletLayout ? value : value.r;
  double _font(double value) => tabletLayout ? value : value.sp;
  Widget _expandOnTablet(Widget child) =>
      tabletLayout ? Expanded(child: child) : child;

  Widget _infoChip({
    required IconData icon,
    required String label,
    Color foreground = const Color(0xFF43546F),
    Color background = const Color(0xFFF3F6FA),
  }) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: _width(260)),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: _width(9),
          vertical: _height(6),
        ),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(_radius(9)),
        ),
        child: Row(
          mainAxisSize: tabletLayout ? MainAxisSize.min : MainAxisSize.max,
          children: [
            Icon(icon, size: _width(14), color: foreground),
            SizedBox(width: _width(5)),
            Flexible(
              fit: tabletLayout ? FlexFit.loose : FlexFit.tight,
              child: Text(
                label,
                softWrap: true,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: _font(10.5),
                  fontWeight: FontWeight.w600,
                  color: foreground,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final priceText = amenity.priceDisplay;
    final hasValidPrice = priceText != 'Price unavailable';
    final isFree = priceText == 'Free';
    final displayPrice = priceText == 'Free'
        ? 'free'.tr()
        : priceText == 'Price unavailable'
        ? 'price_unavailable'.tr()
        : priceText.endsWith('/day')
        ? priceText.substring(0, priceText.length - 4).trim()
        : priceText;
    final feeBadge = !hasValidPrice
        ? 'fee_not_set'.tr()
        : isFree
        ? 'free'.tr()
        : 'paid'.tr();

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(_radius(20)),
        child: Ink(
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.94),
            borderRadius: BorderRadius.circular(_radius(20)),
            border: Border.all(color: Colors.white.withValues(alpha: 0.96)),
            boxShadow: const [
              BoxShadow(
                color: Color(0x0F173A63),
                blurRadius: 18,
                offset: Offset(0, 7),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.vertical(
                  top: Radius.circular(_radius(20)),
                ),
                child: tabletLayout
                    ? AspectRatio(
                        aspectRatio: 2,
                        child: FacilityImage(amenity: amenity, height: 132),
                      )
                    : FacilityImage(amenity: amenity, height: 132),
              ),
              _expandOnTablet(
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    _width(16),
                    _height(15),
                    _width(16),
                    _height(16),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            amenity.name,
                            softWrap: true,
                            style: TextStyle(
                              fontSize: _font(18),
                              height: 1.15,
                              fontWeight: FontWeight.w800,
                              color: const Color(0xFF0E2247),
                            ),
                          ),
                          SizedBox(height: _height(6)),
                          Wrap(
                            spacing: _width(8),
                            runSpacing: _height(5),
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                amenity.type,
                                style: TextStyle(
                                  fontSize: _font(12),
                                  fontWeight: FontWeight.w600,
                                  color: const Color(0xFF667792),
                                ),
                              ),
                              if (amenity.buildingName != null) ...[
                                Icon(
                                  Icons.location_on_outlined,
                                  size: _width(14),
                                  color: const Color(0xFF667792),
                                ),
                                Text(
                                  amenity.buildingName!,
                                  softWrap: true,
                                  style: TextStyle(
                                    fontSize: _font(12),
                                    color: const Color(0xFF667792),
                                  ),
                                ),
                              ],
                              Container(
                                padding: EdgeInsets.symmetric(
                                  horizontal: _width(10),
                                  vertical: _height(6),
                                ),
                                decoration: BoxDecoration(
                                  color: amenity.isAvailable
                                      ? const Color(0xFFE7F8EE)
                                      : const Color(0xFFFFECEC),
                                  borderRadius: BorderRadius.circular(
                                    _radius(999),
                                  ),
                                ),
                                child: Text(
                                  amenity.isAvailable
                                      ? 'available'.tr()
                                      : 'unavailable'.tr(),
                                  style: TextStyle(
                                    fontSize: _font(9.5),
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.3,
                                    color: amenity.isAvailable
                                        ? const Color(0xFF078A49)
                                        : const Color(0xFFD23D3D),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),

                      if (amenity.description != null) ...[
                        SizedBox(height: _height(12)),
                        Text(
                          amenity.description!,
                          softWrap: true,
                          style: TextStyle(
                            fontSize: _font(12.5),
                            height: 1.45,
                            color: const Color(0xFF53627A),
                          ),
                        ),
                      ],

                      SizedBox(height: _height(14)),

                      Container(
                        width: double.infinity,
                        padding: EdgeInsets.symmetric(
                          horizontal: _width(13),
                          vertical: _height(11),
                        ),
                        decoration: BoxDecoration(
                          color: isFree
                              ? const Color(0xFFF0FBF5)
                              : const Color(0xFFF1F4F7),
                          borderRadius: BorderRadius.circular(_radius(13)),
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: _width(8),
                                vertical: _height(4),
                              ),
                              decoration: BoxDecoration(
                                color: isFree
                                    ? const Color(0xFFD9F5E5)
                                    : const Color(0xFFE5EAF0),
                                borderRadius: BorderRadius.circular(_radius(7)),
                              ),
                              child: Text(
                                feeBadge,
                                style: TextStyle(
                                  fontSize: _font(9.5),
                                  fontWeight: FontWeight.w800,
                                  color: isFree
                                      ? const Color(0xFF078A49)
                                      : const Color(0xFF24364B),
                                ),
                              ),
                            ),
                            SizedBox(width: _width(10)),
                            Expanded(
                              child: Text(
                                displayPrice,
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                  fontSize: _font(16),
                                  fontWeight: FontWeight.w800,
                                  color: isFree
                                      ? const Color(0xFF078A49)
                                      : const Color(0xFF24364B),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                      SizedBox(height: _height(12)),

                      Wrap(
                        spacing: _width(7),
                        runSpacing: _height(7),
                        children: [
                          _infoChip(
                            icon: Icons.schedule_rounded,
                            label: _timeSlotsLabel(amenity.timeSlotsDisplay),
                          ),
                          _infoChip(
                            icon: Icons.people_alt_outlined,
                            label: _capacityLabel(amenity.capacityDisplay),
                          ),
                          if (amenity.bookingDurations.isNotEmpty)
                            _infoChip(
                              icon: Icons.timelapse_rounded,
                              label: amenity.bookingDurations.join(' • '),
                            ),
                          if (amenity.hasPackages)
                            _infoChip(
                              icon: Icons.card_membership_rounded,
                              label: 'packages_available'.tr(),
                              foreground: const Color(0xFF078A49),
                              background: const Color(0xFFEAF9F0),
                            ),
                        ],
                      ),

                      if (tabletLayout) const Spacer(),
                      SizedBox(height: _height(15)),

                      Container(
                        width: double.infinity,
                        padding: EdgeInsets.symmetric(vertical: _height(11)),
                        decoration: BoxDecoration(
                          color: const Color(0xFF24364B),
                          borderRadius: BorderRadius.circular(_radius(12)),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Flexible(
                              child: Text(
                                isLoading ? 'Loading…' : 'view_details_book'.tr(),
                                softWrap: true,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: _font(13),
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            SizedBox(width: _width(6)),
                            if (isLoading)
                              SizedBox(width: _width(18), height: _width(18), child: const CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                            else
                              Icon(
                                Icons.arrow_forward_rounded,
                                size: _width(18),
                                color: Colors.white,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _timeSlotsLabel(String value) {
    if (value == 'No time slots available') {
      return 'no_time_slots_available'.tr();
    }
    final configured = RegExp(
      r'^(\d+) configured time slots$',
    ).firstMatch(value);
    if (configured != null) {
      return 'configured_time_slots'.tr(
        namedArgs: {'count': configured.group(1)!},
      );
    }
    final available = RegExp(r'^(\d+) slots available$').firstMatch(value);
    if (available != null) {
      return 'available_time_slots'.tr(
        namedArgs: {'count': available.group(1)!},
      );
    }
    return value;
  }

  String _capacityLabel(String value) {
    if (value == 'Single booking') return 'single_booking'.tr();
    final capacity = RegExp(r'^Up to (\d+) users$').firstMatch(value);
    if (capacity != null) {
      return 'capacity_users'.tr(namedArgs: {'count': capacity.group(1)!});
    }
    return value;
  }
}

// ============================================
// BOOKING CARD WIDGET
// ============================================

class BookingCard extends StatelessWidget {
  final BookingModel booking;
  final VoidCallback onCancel;

  const BookingCard({super.key, required this.booking, required this.onCancel});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.all(16.w),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(20.r),
        border: Border.all(color: const Color(0xFFE2EAF3)),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF172B4D).withValues(alpha: 0.06),
            blurRadius: 18,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  booking.amenityName,
                  style: TextStyle(
                    fontSize: 16.sp,
                    fontWeight: FontWeight.w700,
                    color: const Color(0xFF172B4D),
                  ),
                ),
              ),
              SizedBox(width: 8.w),
              StatusPill(status: booking.status),
            ],
          ),
          SizedBox(height: 8.h),

          // Booking Type & People
          Row(
            children: [
              Container(
                padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 4.h),
                decoration: BoxDecoration(
                  color: booking.isPackage
                      ? const Color(0xFFEFF6FF)
                      : const Color(0xFFF3F4F6),
                  borderRadius: BorderRadius.circular(6.r),
                ),
                child: Text(
                  booking.isPackage ? booking.packageType! : 'daily'.tr(),
                  style: TextStyle(
                    fontSize: 11.sp,
                    fontWeight: FontWeight.w600,
                    color: booking.isPackage
                        ? const Color(0xFF0E4778)
                        : const Color(0xFF6B7280),
                  ),
                ),
              ),
              SizedBox(width: 8.w),
              if (booking.numberOfPeople > 1) ...[
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 4.h),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF0FDF4),
                    borderRadius: BorderRadius.circular(6.r),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.people, size: 12.w, color: Color(0xFF10B981)),
                      SizedBox(width: 4.w),
                      Text(
                        'people_count'.tr(
                          namedArgs: {'count': '${booking.numberOfPeople}'},
                        ),
                        style: TextStyle(
                          fontSize: 11.sp,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF10B981),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
          SizedBox(height: 8.h),

          // Date & Time
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6.w,
            runSpacing: 4.h,
            children: [
              Icon(
                Icons.access_time,
                size: 16.w,
                color: const Color(0xFF60758E),
              ),
              Text(
                '${booking.formattedDate} • ${booking.timeSlot}',
                softWrap: true,
                style: TextStyle(
                  fontSize: 13.sp,
                  color: const Color(0xFF52627A),
                ),
              ),
            ],
          ),

          // Package Duration (if applicable)
          if (booking.isPackage && booking.packageDuration.isNotEmpty) ...[
            SizedBox(height: 8.h),
            Row(
              children: [
                Icon(
                  Icons.calendar_today,
                  size: 16.w,
                  color: Color(0xFF8A8A8A),
                ),
                SizedBox(width: 6.w),
                Expanded(
                  child: Text(
                    'valid_duration'.tr(
                      namedArgs: {'duration': booking.packageDuration},
                    ),
                    style: TextStyle(fontSize: 12.sp, color: Color(0xFF8A8A8A)),
                  ),
                ),
              ],
            ),
          ],

          // Price
          if (booking.price > 0) ...[
            SizedBox(height: 8.h),
            Row(
              children: [
                Icon(
                  Icons.payments_outlined,
                  size: 16.w,
                  color: Color(0xFF8A8A8A),
                ),
                SizedBox(width: 6.w),
                Text(
                  '₹${booking.price.toStringAsFixed(0)}',
                  style: TextStyle(
                    fontSize: 13.sp,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF0E4778),
                  ),
                ),
              ],
            ),
          ],

          SizedBox(height: 16.h),
          if (booking.id != null)
            ResidentFacilityBookingActions(
              bookingId: booking.id!,
              showAmount: false,
            ),
          if (booking.id == null)
            SizedBox(
              width: double.infinity,
              height: 44.h,
              child: OutlinedButton(
                onPressed: booking.status == 'cancelled' ? null : onCancel,
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: Color(0xFFFF5757), width: 1.5),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8.r),
                  ),
                  disabledForegroundColor: const Color(0xFF9B9B9B),
                ),
                child: Text(
                  booking.status == 'cancelled'
                      ? 'cancelled'.tr()
                      : 'cancel_booking'.tr(),
                  style: TextStyle(
                    fontSize: 15.sp,
                    fontWeight: FontWeight.w600,
                    color: booking.status == 'cancelled'
                        ? const Color(0xFF9B9B9B)
                        : const Color(0xFFFF5757),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ============================================
// STATUS PILL WIDGET
// ============================================

class StatusPill extends StatelessWidget {
  final String status;

  const StatusPill({super.key, required this.status});

  Color get _backgroundColor {
    switch (status.toLowerCase()) {
      case 'confirmed':
      case 'completed':
        return const Color(0xFFE5F6E9);
      case 'pending':
        return const Color(0xFFFFF4E6);
      case 'cancelled':
        return const Color(0xFFFFECEC);
      default:
        return const Color(0xFFE5F6E9);
    }
  }

  Color get _textColor {
    switch (status.toLowerCase()) {
      case 'confirmed':
      case 'completed':
        return const Color(0xFF0AA03C);
      case 'pending':
        return const Color(0xFFFF9800);
      case 'cancelled':
        return const Color(0xFFFF5757);
      default:
        return const Color(0xFF0AA03C);
    }
  }

  String get _displayText {
    final normalized = status.toLowerCase();
    final key = switch (normalized) {
      'pending' => 'pending',
      'confirmed' => 'confirmed',
      'completed' => 'completed',
      'cancelled' || 'canceled' => 'cancelled',
      _ => null,
    };
    return key == null ? status : key.tr();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 4.h),
      decoration: BoxDecoration(
        color: _backgroundColor,
        borderRadius: BorderRadius.circular(12.r),
      ),
      child: Text(
        _displayText,
        style: TextStyle(
          fontSize: 12.sp,
          fontWeight: FontWeight.w600,
          color: _textColor,
        ),
      ),
    );
  }
}

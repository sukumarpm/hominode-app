import 'dart:async';
import '../widgets/resident_facility_booking_actions.dart';
// lib/src/screens/my_bookings_screen.dart
// My Bookings Screen

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import '../services/my_bookings_reader.dart';
import '../services/facility_booking_info.dart';
import '../widgets/skeleton_loader.dart';
import '../widgets/resident_visitor_page_background.dart';

// ============================================================================
// MY BOOKINGS SCREEN
// ============================================================================
class MyBookingsScreen extends StatefulWidget {
  const MyBookingsScreen({super.key});

  @override
  State<MyBookingsScreen> createState() => _MyBookingsScreenState();
}

class _MyBookingsScreenState extends State<MyBookingsScreen> {
  late Stream<List<Map<String, dynamic>>> _bookingsStream;
  String _selectedTab = 'upcoming';
  Timer? _expiryTimer;

  @override
  void initState() {
    super.initState();
    _bookingsStream = MyBookingsReader().watch();
    _expiryTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _expiryTimer?.cancel();
    super.dispose();
  }

  List<Map<String, dynamic>> _filterBookings(
    List<Map<String, dynamic>> bookings,
  ) {
    final now = DateTime.now();
    return bookings
        .where((booking) => _selectedTab == 'rejected'
            ? facilityPaymentStatus(booking, expired: facilityReservationExpired(booking)) == 'report_rejected'
            : bookingCategory(booking, now) == _selectedTab)
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF4F7FB),
      appBar: AppBar(
        title: Text('my_bookings'.tr()),
        backgroundColor: Colors.white.withValues(alpha: .82),
        foregroundColor: const Color(0xFF172B4D),
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          color: const Color(0xFF172B4D),
          fontSize: 20.sp,
          fontWeight: FontWeight.w700,
        ),
      ),
      body: ResidentVisitorPageBackground(
        child: Column(
          children: [
            // Tab selector
            Container(
              padding: EdgeInsets.all(16.w),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                children: [
                  _buildTabButton('upcoming'.tr(), 'upcoming'),
                  SizedBox(width: 8.w),
                  _buildTabButton('completed'.tr(), 'completed'),
                  SizedBox(width: 8.w),
                  _buildTabButton('cancelled'.tr(), 'cancelled'),
                  SizedBox(width: 8.w),
                  _buildTabButton('Expired', 'expired'),
                  SizedBox(width: 8.w),
                  _buildTabButton('Rejected', 'rejected'),
                  ],
                ),
              ),
            ),
            // Bookings list
            Expanded(
              child: StreamBuilder<List<Map<String, dynamic>>>(
                stream: _bookingsStream,
                builder: (context, snapshot) {
                  // Loading state
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return ListView.builder(
                      padding: EdgeInsets.all(16.w),
                      itemCount: 3,
                      itemBuilder: (context, index) => Padding(
                        padding: EdgeInsets.only(bottom: 12.h),
                        child: SkeletonLoader(
                          width: double.infinity,
                          height: 140,
                          borderRadius: BorderRadius.circular(12.0.r),
                        ),
                      ),
                    );
                  }

                  // Error state
                  if (snapshot.hasError) {
                    return Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.error_outline,
                            size: 48.w,
                            color: Colors.red,
                          ),
                          SizedBox(height: 16.h),
                          Text('Error: ${snapshot.error}'),
                        ],
                      ),
                    );
                  }

                  final allBookings = snapshot.data ?? [];
                  final filteredBookings = _filterBookings(allBookings);

                  // Empty state
                  if (filteredBookings.isEmpty) {
                    return Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.bookmark_outline,
                            size: 64.w,
                            color: Colors.grey[300],
                          ),
                          SizedBox(height: 16.h),
                          Text(
                            'No $_selectedTab bookings',
                            style: TextStyle(
                              fontSize: 16.sp,
                              color: Colors.grey[600],
                            ),
                          ),
                        ],
                      ),
                    );
                  }

                  // Bookings list
                  return ListView.builder(
                    padding: EdgeInsets.all(16.w),
                    itemCount: filteredBookings.length,
                    itemBuilder: (context, index) {
                      final booking = filteredBookings[index];
                      return _buildBookingCard(context, booking);
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabButton(String label, String value) {
    final isSelected = _selectedTab == value;

    return GestureDetector(
        onTap: () => setState(() => _selectedTab = value),
        child: Container(
          padding: EdgeInsets.symmetric(vertical: 10.h, horizontal: 14.w),
          decoration: BoxDecoration(
            color: isSelected
                ? const Color(0xFF172B4D)
                : Colors.white.withValues(alpha: 0.82),
            borderRadius: BorderRadius.circular(18.r),
            border: Border.all(
              color: isSelected ? Colors.transparent : const Color(0xFFDCE5EF),
            ),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: const Color(0xFF172B4D).withValues(alpha: 0.12),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              fontSize: 13.sp,
              fontWeight: FontWeight.w600,
              color: isSelected ? Colors.white : const Color(0xFF52627A),
            ),
          ),
        ),
    );
  }

  String _bookingReference(Map<String, dynamic> booking) {
    final id = booking['id']?.toString() ?? '';
    return id.substring(0, id.length < 8 ? id.length : 8).toUpperCase();
  }

  String _displayBookingStatus(Map<String, dynamic> booking) {
    final status = facilityBookingStatus(booking);
    return status == 'cancelled' &&
        facilityPaymentStatus(booking, expired: facilityReservationExpired(booking)) == 'report_rejected'
        ? 'rejected'
        : status;
  }

  Widget _buildBookingCard(BuildContext context, Map<String, dynamic> booking) {
    final date = booking['date'] as DateTime;
    final status = _displayBookingStatus(booking);
    final statusColor = _getStatusColor(status);

    return Card(
      margin: EdgeInsets.only(bottom: 12.h),
      elevation: 0,
      color: Colors.white.withValues(alpha: 0.92),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20.r),
        side: const BorderSide(color: Color(0xFFE2EAF3)),
      ),
      child: InkWell(
        onTap: () => _showBookingDetails(context, booking),
        borderRadius: BorderRadius.circular(12.r),
        child: Padding(
          padding: EdgeInsets.all(16.w),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Amenity name and status
              Row(
                children: [
                  Container(
                    width: 48.w,
                    height: 48.h,
                    decoration: BoxDecoration(
                      color: const Color(0xFFE8FDEB),
                      borderRadius: BorderRadius.circular(12.r),
                    ),
                    child: Icon(
                      Icons.bookmark_outline,
                      color: Color(0xFF10B981),
                      size: 24.w,
                    ),
                  ),
                  SizedBox(width: 12.w),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          booking['amenityName'] ?? 'Amenity',
                          style: TextStyle(
                            fontSize: 16.sp,
                            fontWeight: FontWeight.w700,
                            color: const Color(0xFF172B4D),
                          ),
                        ),
                        Text(
                          facilityPeopleLabel(booking['numberOfPeople']),
                          style: TextStyle(
                            fontSize: 13.sp,
                            color: const Color(0xFF64748B),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    constraints: BoxConstraints(maxWidth: 130.w),
                    padding: EdgeInsets.symmetric(
                      horizontal: 8.w,
                      vertical: 4.h,
                    ),
                    decoration: BoxDecoration(
                      color: statusColor.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(6.r),
                    ),
                    child: Text(
                      facilityStatus(status).toUpperCase(),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11.sp,
                        fontWeight: FontWeight.w600,
                        color: statusColor,
                      ),
                    ),
                  ),
                ],
              ),
              SizedBox(height: 12.h),
              Text('Booking ID: ${_bookingReference(booking)}', style: TextStyle(fontSize: 13.sp, color: const Color(0xFF64748B))),
              SizedBox(height: 8.h),
              // Date and time
              Row(
                children: [
                  Icon(Icons.calendar_today, size: 16.w, color: Colors.grey),
                  SizedBox(width: 8.w),
                  Text(
                    _bookingDateLabel(booking, date),
                    style: TextStyle(fontSize: 13.sp),
                  ),
                  SizedBox(width: 16.w),
                  Icon(Icons.access_time, size: 16.w, color: Colors.grey),
                  SizedBox(width: 8.w),
                  Text(
                    facilityTimeSlot(booking['timeSlot']?.toString() ?? 'Not specified'),
                    style: TextStyle(fontSize: 13.sp),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showBookingDetails(BuildContext context, Map<String, dynamic> booking) {
    final original = booking;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20.r)),
      ),
      builder: (sheetContext) => ResidentFacilityBookingActions(
        bookingId: original['id'] as String,
        onCompleted: (message) {
          Navigator.pop(sheetContext);
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(message)));
        },
        detailsBuilder: (context, current, actions, footer) {
          final booking = {...original, ...current};
          final displayStatus = _displayBookingStatus(booking);
          final date =
              bookingInstant(current['date']) ?? original['date'] as DateTime;
          final created =
              bookingInstant(current['createdAt']) ??
              original['createdAt'] as DateTime;
          return SingleChildScrollView(
            child: Padding(
              padding: EdgeInsets.all(20.w),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Header
                  Row(
                    children: [
                      Container(
                        width: 56.w,
                        height: 56.h,
                        decoration: BoxDecoration(
                          color: const Color(0xFFE8FDEB),
                          borderRadius: BorderRadius.circular(12.r),
                        ),
                        child: Icon(
                          Icons.bookmark_outline,
                          color: Color(0xFF10B981),
                          size: 28.w,
                        ),
                      ),
                      SizedBox(width: 16.w),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              booking['amenityName'] ?? 'Amenity',
                              style: TextStyle(
                                fontSize: 18.sp,
                                fontWeight: FontWeight.w700,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                            ),
                            SizedBox(height: 4.h),
                            Text('Booking ID: ${_bookingReference(original)}', style: Theme.of(context).textTheme.bodySmall),
                            Container(
                              margin: EdgeInsets.only(top: 4.h),
                              padding: EdgeInsets.symmetric(
                                horizontal: 8.w,
                                vertical: 2.h,
                              ),
                              decoration: BoxDecoration(
                                color: _getStatusColor(
                                  displayStatus,
                                ).withOpacity(0.1),
                                borderRadius: BorderRadius.circular(4.r),
                              ),
                              child: Text(
                                facilityStatus(displayStatus).toUpperCase(),
                                style: TextStyle(
                                  fontSize: 11.sp,
                                  fontWeight: FontWeight.w600,
                                  color: _getStatusColor(displayStatus),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close booking details',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  SizedBox(height: 24.h),
                  actions,
                  const Divider(height: 28),
                  Text('Booking details',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
                  SizedBox(height: 12.h),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: _buildDetailRow('Date', _bookingDateLabel(booking, date))),
                      SizedBox(width: 12.w),
                      Expanded(child: _buildDetailRow('Time Slot', facilityTimeSlot(booking['timeSlot']?.toString() ?? 'Not specified'))),
                    ],
                  ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: _buildDetailRow('Number of People', facilityPeopleLabel(booking['numberOfPeople']))),
                      SizedBox(width: 12.w),
                      Expanded(child: _buildDetailRow('Booking Type', booking['bookingType'] == 'daily' || booking['bookingType'] == null ? 'Single booking' : facilityStatus(booking['bookingType']))),
                    ],
                  ),
                  if ((booking['notes'] as String?)?.isNotEmpty ?? false)
                    _buildDetailRow('Notes', booking['notes'] ?? ''),
                  _buildDetailRow('Booked On', _formatDateTime(created)),
                  const Divider(height: 24),
                  footer,
                  SizedBox(height: 12.h),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: () => Navigator.pop(context),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0E4778),
                        padding: EdgeInsets.symmetric(vertical: 12.h),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8.r),
                        ),
                      ),
                      child: const Text(
                        'Close',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildDetailRow(String label, String value) {
    return Padding(
      padding: EdgeInsets.only(bottom: 16.h),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12.sp,
              color: Colors.grey[600],
              fontWeight: FontWeight.w500,
            ),
          ),
          SizedBox(height: 4.h),
          Text(
            value,
            style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.onSurface),
          ),
        ],
      ),
    );
  }

  Color _getStatusColor(String status) {
    switch (status.toLowerCase()) {
      case 'confirmed':
      case 'completed':
        return const Color(0xFF10B981);
      case 'cancellation_requested':
      case 'pending':
        return const Color(0xFFF59E0B);
      case 'rejected':
      case 'cancelled':
        return const Color(0xFFEF4444);
      case 'expired':
        return const Color(0xFF64748B);
      default:
        return Colors.grey;
    }
  }

  String _bookingDateLabel(Map<String, dynamic> booking, DateTime date) {
    final key = booking['bookingDateKey'];
    return key is String && key.isNotEmpty
        ? facilityDayLabel(key)
        : '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }

  String _formatDateTime(DateTime date) {
    return '${date.day}/${date.month}/${date.year} at ${date.hour}:${date.minute.toString().padLeft(2, '0')}';
  }
}

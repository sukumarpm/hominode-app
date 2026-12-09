import 'dart:convert';

import '../services/facility_finance.dart';
import 'facility_booking_actions.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import '../services/amenity_service.dart';

class ViewAllBookingsModal extends StatefulWidget {
  const ViewAllBookingsModal({super.key});

  @override
  State<ViewAllBookingsModal> createState() => _ViewAllBookingsModalState();
}

class _ViewAllBookingsModalState extends State<ViewAllBookingsModal> {
  final AmenityService _amenityService = AmenityService();
  String _selectedFilter = 'all'; // all, pending, approved, rejected, cancelled

  @override
  Widget build(BuildContext context) {
    return Container(
      height: MediaQuery.of(context).size.height * 0.9,
      decoration: BoxDecoration(
        color: Color(0xFFF7F8FA),
        borderRadius: BorderRadius.vertical(top: Radius.circular(20.r)),
      ),
      child: Column(
        children: [
          // Header
          Container(
            padding: EdgeInsets.all(20.w),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.vertical(top: Radius.circular(20.r)),
              border: Border(bottom: BorderSide(color: Color(0xFFE5E7EB))),
            ),
            child: Column(
              children: [
                // Drag Handle
                Container(
                  width: 40.w,
                  height: 4.h,
                  margin: EdgeInsets.only(bottom: 16.h),
                  decoration: BoxDecoration(
                    color: const Color(0xFFD1D5DB),
                    borderRadius: BorderRadius.circular(2.r),
                  ),
                ),
                // Title and Close
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'All Bookings',
                        style: TextStyle(
                          fontSize: 20.sp,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF111827),
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                      color: const Color(0xFF6B7280),
                    ),
                  ],
                ),
                SizedBox(height: 16.h),
                // Filter Chips
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _buildFilterChip('All', 'all'),
                      SizedBox(width: 8.w),
                      _buildFilterChip('Pending', 'pending'),
                      SizedBox(width: 8.w),
                      _buildFilterChip('Approved', 'approved'),
                      SizedBox(width: 8.w),
                      _buildFilterChip('Rejected', 'rejected'),
                      SizedBox(width: 8.w),
                      _buildFilterChip('Cancelled', 'cancelled'),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // Bookings List
          Expanded(
            child: StreamBuilder<List<AmenityBookingModel>>(
              stream: _amenityService.getBookings(),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }

                if (snapshot.hasError) {
                  return Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.error_outline,
                          size: 48.w,
                          color: Color(0xFFEF4444),
                        ),
                        SizedBox(height: 16.h),
                        Text(
                          'Error loading bookings',
                          style: const TextStyle(color: Color(0xFF6B7280)),
                        ),
                      ],
                    ),
                  );
                }

                var bookings = snapshot.data ?? [];

                // Apply filter
                if (_selectedFilter != 'all') {
                  bookings = bookings
                      .where((b) => b.status.toLowerCase() == _selectedFilter)
                      .toList();
                }

                if (bookings.isEmpty) {
                  return Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.event_busy,
                          size: 56.w,
                          color: Colors.grey[400],
                        ),
                        SizedBox(height: 12.h),
                        Text(
                          _selectedFilter == 'all'
                              ? 'No bookings yet'
                              : 'No $_selectedFilter bookings',
                          style: TextStyle(
                            fontSize: 15.sp,
                            color: Colors.grey[600],
                          ),
                        ),
                      ],
                    ),
                  );
                }

                return ListView.builder(
                  padding: EdgeInsets.all(20.w),
                  itemCount: bookings.length,
                  itemBuilder: (context, index) {
                    return Padding(
                      padding: EdgeInsets.only(bottom: 16.h),
                      child: _buildFullBookingCard(bookings[index]),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterChip(String label, String value) {
    final isSelected = _selectedFilter == value;
    return GestureDetector(
      onTap: () {
        setState(() {
          _selectedFilter = value;
        });
      },
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 8.h),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFF0E4778) : Colors.white,
          borderRadius: BorderRadius.circular(20.r),
          border: Border.all(
            color: isSelected
                ? const Color(0xFF0E4778)
                : const Color(0xFFD1D5DB),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 14.sp,
            fontWeight: FontWeight.w500,
            color: isSelected ? Colors.white : const Color(0xFF6B7280),
          ),
        ),
      ),
    );
  }

  Widget _buildFullBookingCard(AmenityBookingModel booking) {
    final paymentReport = booking.financialData['paymentReport'] is Map
        ? Map<String, dynamic>.from(booking.financialData['paymentReport'] as Map)
        : null;
    final bookingStatus = booking.statusDisplay;
    final paymentStatus = booking.paymentStatus == null
        ? 'Not required'
        : booking.paymentStatus == 'payment_reported'
            ? 'Payment reported'
            : facilityStatus(booking.paymentStatus);
    final cancellationStatus = booking.financialData['cancellationStatus'] == null
        ? 'Not requested'
        : facilityStatus(booking.financialData['cancellationStatus']);
    final reportedMethod = _formatPaymentMethod(
      paymentReport?['paymentMethod'] ?? booking.paymentMethod,
    );

    return Container(
      padding: EdgeInsets.all(18.w),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16.r),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      booking.amenityName.isEmpty
                          ? 'Facility Booking'
                          : booking.amenityName,
                      style: TextStyle(
                        fontSize: 18.sp,
                        fontWeight: FontWeight.w700,
                        color: const Color(0xFF0F172A),
                      ),
                    ),
                    SizedBox(height: 4.h),
                    Text(
                      'Booking ID: ${booking.id.substring(0, 8).toUpperCase()}',
                      style: TextStyle(
                        fontSize: 12.sp,
                        color: const Color(0xFF64748B),
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 6.h),
                decoration: BoxDecoration(
                  color: booking.statusColor.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(999.r),
                ),
                child: Text(
                  bookingStatus,
                  style: TextStyle(
                    fontSize: 12.sp,
                    fontWeight: FontWeight.w600,
                    color: booking.statusColor,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 12.h),
          Row(
            children: [
              Expanded(
                child: _buildStatusSummaryTile(
                  'Booking',
                  bookingStatus,
                  const Color(0xFF0E4778),
                ),
              ),
              SizedBox(width: 8.w),
              Expanded(
                child: _buildStatusSummaryTile(
                  'Payment',
                  paymentStatus,
                  booking.paymentStatusColor,
                ),
              ),
              SizedBox(width: 8.w),
              Expanded(
                child: _buildStatusSummaryTile(
                  'Cancellation',
                  cancellationStatus,
                  const Color(0xFF7C3AED),
                ),
              ),
            ],
          ),
          SizedBox(height: 10.h),
          Row(
            children: [
              Expanded(
                child: _buildCompactInfoTile(
                  'Date',
                  booking.formattedDate.isEmpty
                      ? 'Not recorded'
                      : booking.formattedDate,
                ),
              ),
              SizedBox(width: 8.w),
              Expanded(
                child: _buildCompactInfoTile(
                  'Time slot',
                  booking.formattedTime.isEmpty
                      ? 'Not recorded'
                      : booking.formattedTime,
                ),
              ),
            ],
          ),
          SizedBox(height: 8.h),
          Row(
            children: [
              Expanded(
                child: _buildCompactInfoTile(
                  'Resident',
                  booking.residentName.isEmpty
                      ? 'Not recorded'
                      : booking.residentName,
                ),
              ),
              SizedBox(width: 8.w),
              Expanded(
                child: _buildCompactInfoTile(
                  'Building',
                  booking.buildingName.isEmpty
                      ? 'Not recorded'
                      : booking.buildingName,
                ),
              ),
            ],
          ),
          SizedBox(height: 8.h),
          Row(
            children: [
              Expanded(
                child: _buildCompactInfoTile(
                  'Unit',
                  booking.flatLabel.isEmpty ? booking.flatId : booking.flatLabel,
                ),
              ),
              SizedBox(width: 8.w),
              Expanded(
                child: _buildCompactInfoTile(
                  'Participants',
                  booking.membersDisplay,
                ),
              ),
            ],
          ),
          SizedBox(height: 12.h),
          Container(
            padding: EdgeInsets.all(14.w),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(12.r),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.currency_rupee,
                      size: 18.w,
                      color: const Color(0xFF0E4778),
                    ),
                    SizedBox(width: 8.w),
                    Text(
                      'Payment',
                      style: TextStyle(
                        fontSize: 14.sp,
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFF0F172A),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '₹${booking.amount.toStringAsFixed(0)}',
                      style: TextStyle(
                        fontSize: 24.sp,
                        fontWeight: FontWeight.w700,
                        color: const Color(0xFF0E4778),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: 8.h),
                _buildDetailRow('Payment status', paymentStatus),
                SizedBox(height: 6.h),
                _buildDetailRow('Payment method', reportedMethod),
                if (paymentReport?['status'] != null) ...[
                  SizedBox(height: 6.h),
                  _buildDetailRow(
                    'Reported status',
                    facilityStatus(paymentReport?['status']),
                  ),
                ],
                if (paymentReport?['transactionReference'] != null &&
                    paymentReport!['transactionReference']
                        .toString()
                        .trim()
                        .isNotEmpty) ...[
                  SizedBox(height: 6.h),
                  _buildDetailRow(
                    'Transaction reference',
                    paymentReport['transactionReference'].toString(),
                  ),
                ],
                if (paymentReport?['proofAssetId'] != null) ...[
                  SizedBox(height: 10.h),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: () => _showPrivateProofDialog(
                        paymentReport!['proofAssetId'].toString(),
                        title: 'Private payment proof',
                      ),
                      icon: const Icon(Icons.receipt_long_outlined, size: 18),
                      label: const Text('View payment proof'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF0E4778),
                        side: BorderSide(
                          color: const Color(0xFF0E4778).withOpacity(0.35),
                        ),
                        minimumSize: Size(170.w, 40.h),
                        padding: EdgeInsets.symmetric(
                          horizontal: 12.w,
                          vertical: 10.h,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10.r),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (booking.financialData['cancellationStatus'] == 'requested') ...[
            SizedBox(height: 10.h),
            Text(
              'Cancellation requested: ${booking.financialData['cancellationReason'] ?? 'No reason provided'}',
              style: TextStyle(
                fontSize: 13.sp,
                fontWeight: FontWeight.w600,
                color: const Color(0xFF7F1D1D),
              ),
            ),
          ],
          SizedBox(height: 10.h),
          if (booking.financialData['facilityFinancialVersion'] == 1 ||
              booking.financialData['cancellationStatus'] == 'requested')
            FacilityBookingActions(bookingId: booking.id),
          if (booking.financialData['facilityFinancialVersion'] != 1 &&
              booking.financialData['cancellationStatus'] != 'requested' &&
              booking.status == 'pending') ...[
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => _rejectBooking(booking),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFDC2626),
                      side: const BorderSide(color: Color(0xFFDC2626)),
                      minimumSize: Size(double.infinity, 42.h),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10.r),
                      ),
                    ),
                    child: Text(
                      'Reject',
                      style: TextStyle(
                        fontSize: 14.sp,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                SizedBox(width: 10.w),
                Expanded(
                  child: ElevatedButton(
                    onPressed: () => _approveBooking(booking),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF0E4778),
                      foregroundColor: Colors.white,
                      minimumSize: Size(double.infinity, 42.h),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10.r),
                      ),
                      elevation: 0,
                    ),
                    child: Text(
                      'Approve',
                      style: TextStyle(
                        fontSize: 14.sp,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (booking.financialData['facilityFinancialVersion'] != 1 &&
              booking.financialData['cancellationStatus'] != 'requested' &&
              (booking.status == 'approved' ||
                  booking.status == 'confirmed')) ...[
            SizedBox(height: 10.h),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: () => _cancelBooking(booking),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFDC2626),
                  side: const BorderSide(color: Color(0xFFDC2626)),
                  minimumSize: Size(double.infinity, 42.h),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10.r),
                  ),
                ),
                child: Text(
                  'Cancel booking',
                  style: TextStyle(
                    fontSize: 14.sp,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
          SizedBox(height: 8.h),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            childrenPadding: EdgeInsets.only(bottom: 4.h),
            title: Text(
              'More details',
              style: TextStyle(
                fontSize: 13.sp,
                fontWeight: FontWeight.w600,
                color: const Color(0xFF0E4778),
              ),
            ),
            children: [
              if (booking.packageType != null) ...[
                _buildDetailRow('Package', booking.packageDisplay),
                if (booking.packageDurationDisplay.isNotEmpty) ...[
                  SizedBox(height: 6.h),
                  _buildDetailRow('Validity', booking.packageDurationDisplay),
                ],
                if (booking.packageDurationDays != null) ...[
                  SizedBox(height: 6.h),
                  _buildDetailRow(
                    'Duration',
                    '${booking.packageDurationDays} days',
                  ),
                ],
                SizedBox(height: 10.h),
              ],
              if (booking.capacityDisplay.isNotEmpty) ...[
                _buildDetailRow('Capacity', booking.capacityDisplay),
                SizedBox(height: 10.h),
              ],
              if (booking.phone.isNotEmpty) ...[
                _buildDetailRow('Phone', booking.phone),
                SizedBox(height: 6.h),
              ],
              if (booking.email != null && booking.email!.isNotEmpty) ...[
                _buildDetailRow('Email', booking.email!),
                SizedBox(height: 6.h),
              ],
              if (booking.bookingType != null) ...[
                _buildDetailRow(
                  'Booking type',
                  _normalizeText(booking.bookingType!),
                ),
                SizedBox(height: 6.h),
              ],
              if (booking.notes != null && booking.notes!.isNotEmpty) ...[
                _buildDetailRow('Notes', booking.notes!),
                SizedBox(height: 6.h),
              ],
              if (booking.familyMemberNames != null &&
                  booking.familyMemberNames!.isNotEmpty) ...[
                Text(
                  'Participants',
                  style: TextStyle(
                    fontSize: 13.sp,
                    fontWeight: FontWeight.w600,
                    color: const Color(0xFF334155),
                  ),
                ),
                SizedBox(height: 6.h),
                ...booking.familyMemberNames!.map(
                  (name) => Padding(
                    padding: EdgeInsets.only(bottom: 4.h),
                    child: Row(
                      children: [
                        Icon(
                          Icons.person_outline,
                          size: 15.w,
                          color: const Color(0xFF64748B),
                        ),
                        SizedBox(width: 6.w),
                        Expanded(
                          child: Text(
                            name,
                            style: TextStyle(
                              fontSize: 12.sp,
                              color: const Color(0xFF334155),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                SizedBox(height: 8.h),
              ],
              if (booking.createdAt != null) ...[
                _buildTimestampRow('Created', booking.createdAt!),
              ],
              if (booking.bookedAt != null) ...[
                SizedBox(height: 6.h),
                _buildTimestampRow('Booked', booking.bookedAt!),
              ],
              if (booking.approvedAt != null) ...[
                SizedBox(height: 6.h),
                _buildTimestampRow('Approved', booking.approvedAt!),
              ],
              if (booking.rejectedAt != null) ...[
                SizedBox(height: 6.h),
                _buildTimestampRow('Rejected', booking.rejectedAt!),
              ],
              if (booking.cancelledAt != null) ...[
                SizedBox(height: 6.h),
                _buildTimestampRow('Cancelled', booking.cancelledAt!),
              ],
              if (booking.updatedAt != null) ...[
                SizedBox(height: 6.h),
                _buildTimestampRow('Last updated', booking.updatedAt!),
              ],
              if (booking.rejectionReason != null &&
                  booking.rejectionReason!.isNotEmpty) ...[
                SizedBox(height: 8.h),
                Container(
                  width: double.infinity,
                  padding: EdgeInsets.all(10.w),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEE2E2),
                    borderRadius: BorderRadius.circular(10.r),
                    border: Border.all(
                      color: const Color(0xFFEF4444).withOpacity(0.25),
                    ),
                  ),
                  child: Text(
                    'Rejection reason: ${booking.rejectionReason}',
                    style: TextStyle(
                      fontSize: 12.sp,
                      color: const Color(0xFF991B1B),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  String _normalizeText(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return 'Not recorded';
    return trimmed
        .replaceAll(RegExp(r'[_-]+'), ' ')
        .split(' ')
        .where((part) => part.trim().isNotEmpty)
        .map(
          (part) =>
              '${part.substring(0, 1).toUpperCase()}${part.substring(1).toLowerCase()}',
        )
        .join(' ');
  }

  String _formatPaymentMethod(String? value) {
    final method = (value ?? '').trim().toLowerCase();
    return switch (method) {
      '' => 'Not recorded',
      'upi' => 'UPI',
      'bank_transfer' => 'Bank transfer',
      'cash' => 'Cash',
      _ => _normalizeText(method),
    };
  }

  Widget _buildStatusSummaryTile(String label, String value, Color color) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 9.h),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12.r),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        color: Colors.white,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11.sp,
              fontWeight: FontWeight.w500,
              color: const Color(0xFF64748B),
            ),
          ),
          SizedBox(height: 4.h),
          Text(
            value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.sp,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactInfoTile(String label, String value) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 9.h),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12.r),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        color: Colors.white,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11.sp,
              fontWeight: FontWeight.w500,
              color: const Color(0xFF64748B),
            ),
          ),
          SizedBox(height: 4.h),
          Text(
            value,
            style: TextStyle(
              fontSize: 13.sp,
              fontWeight: FontWeight.w600,
              color: const Color(0xFF0F172A),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showPrivateProofDialog(
    String assetId, {
    required String title,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (context) {
        final result = FirebaseFunctions.instanceFor(
          region: 'asia-southeast1',
        ).httpsCallable('readStorageImage').call({'assetId': assetId});
        return AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16.r)),
          title: Text(title),
          content: FutureBuilder<dynamic>(
            future: result,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Text('Proof access unavailable.');
              }
              if (!snapshot.hasData) {
                return const SizedBox(
                  height: 56,
                  width: 56,
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              return Image.memory(
                base64Decode(snapshot.data.data['base64'] as String),
                errorBuilder: (_, __, ___) =>
                    const Text('Proof could not be displayed.'),
              );
            },
          ),
          actions: [
            OutlinedButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }

  Widget _buildDetailRow(String label, String value) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          '$label:',
          style: TextStyle(fontSize: 13.sp, color: Color(0xFF6B7280)),
        ),
        Flexible(
          child: Text(
            value,
            style: TextStyle(
              fontSize: 13.sp,
              fontWeight: FontWeight.w500,
              color: Color(0xFF374151),
            ),
            textAlign: TextAlign.right,
          ),
        ),
      ],
    );
  }

  Widget _buildTimestampRow(String label, DateTime timestamp) {
    final formatted =
        '${timestamp.day}/${timestamp.month}/${timestamp.year} ${timestamp.hour}:${timestamp.minute.toString().padLeft(2, '0')}';
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          '$label:',
          style: TextStyle(fontSize: 12.sp, color: Color(0xFF6B7280)),
        ),
        Text(
          formatted,
          style: TextStyle(fontSize: 12.sp, color: Color(0xFF374151)),
        ),
      ],
    );
  }

  Future<void> _approveBooking(AmenityBookingModel booking) async {
    try {
      await _amenityService.approveBooking(booking.id);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Booking approved successfully'),
            backgroundColor: Color(0xFF10B981),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error: $e'),
            backgroundColor: const Color(0xFFEF4444),
          ),
        );
      }
    }
  }

  Future<void> _rejectBooking(AmenityBookingModel booking) async {
    final reason = await showDialog<String>(
      context: context,
      builder: (context) {
        final controller = TextEditingController();
        return AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16.r)),
          titlePadding: EdgeInsets.fromLTRB(24.w, 20.h, 24.w, 0),
          contentPadding: EdgeInsets.fromLTRB(24.w, 14.h, 24.w, 0),
          actionsPadding: EdgeInsets.fromLTRB(16.w, 0, 16.w, 16.h),
          title: const Text('Reject Booking'),
          content: TextField(
            controller: controller,
            decoration: const InputDecoration(
              labelText: 'Reason (optional)',
              hintText: 'Enter rejection reason',
            ),
            maxLines: 3,
          ),
          actions: [
            OutlinedButton(
              onPressed: () => Navigator.pop(context),
              style: OutlinedButton.styleFrom(
                minimumSize: Size(110.w, 40.h),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10.r),
                ),
              ),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, controller.text),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFDC2626),
                foregroundColor: Colors.white,
                minimumSize: Size(110.w, 40.h),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10.r),
                ),
              ),
              child: const Text('Reject'),
            ),
          ],
        );
      },
    );

    if (reason != null) {
      try {
        await _amenityService.rejectBooking(
          booking.id,
          reason.isEmpty ? null : reason,
        );

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Booking rejected'),
              backgroundColor: Color(0xFFEF4444),
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Error: $e'),
              backgroundColor: const Color(0xFFEF4444),
            ),
          );
        }
      }
    }
  }

  Future<void> _cancelBooking(AmenityBookingModel booking) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16.r)),
        titlePadding: EdgeInsets.fromLTRB(24.w, 20.h, 24.w, 0),
        contentPadding: EdgeInsets.fromLTRB(24.w, 14.h, 24.w, 0),
        actionsPadding: EdgeInsets.fromLTRB(16.w, 0, 16.w, 16.h),
        title: const Text('Cancel Booking'),
        content: Text(
          'Are you sure you want to cancel this booking for ${booking.residentName}?',
        ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(context, false),
            style: OutlinedButton.styleFrom(
              minimumSize: Size(110.w, 40.h),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10.r),
              ),
            ),
            child: const Text('No'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFDC2626),
              foregroundColor: Colors.white,
              minimumSize: Size(130.w, 40.h),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10.r),
              ),
            ),
            child: const Text('Yes, Cancel'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      try {
        await _amenityService.cancelBooking(booking.id);

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Booking cancelled successfully'),
              backgroundColor: Color(0xFF10B981),
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Error: $e'),
              backgroundColor: const Color(0xFFEF4444),
            ),
          );
        }
      }
    }
  }
}

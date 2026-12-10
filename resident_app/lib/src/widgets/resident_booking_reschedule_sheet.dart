import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import '../services/facility_booking_info.dart';
import 'calendar_grid.dart';
import 'package:hominode_time/community_time.dart';

class ResidentBookingRescheduleSheet extends StatefulWidget {
  const ResidentBookingRescheduleSheet({
    super.key,
    required this.bookingId,
    required this.booking,
    required this.amenity,
    required this.invoke,
  });
  final String bookingId;
  final Map<String, dynamic> booking, amenity;
  final Future<dynamic> Function(String, Map<String, dynamic>) invoke;
  @override
  State<ResidentBookingRescheduleSheet> createState() =>
      _ResidentBookingRescheduleSheetState();
}

class _ResidentBookingRescheduleSheetState
    extends State<ResidentBookingRescheduleSheet> {
  DateTime? date;
  String? slot;
  Map<String, dynamic> availability = {};
  bool loading = false, saving = false;
  int request = 0;
  String error = '';
  String key(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  String get originalDay {
    if (widget.booking['bookingDateKey'] is String)
      return widget.booking['bookingDateKey'];
    try {
      final value = widget.booking['date'];
      final instant = value is Timestamp ? value.toDate() : value as DateTime;
      return CommunityTime.local(
        instant,
        widget.booking['bookingTimeZone'] as String?,
      ).substring(0, 10);
    } catch (_) {
      return '';
    }
  }

  bool current(String s) =>
      date != null &&
      key(date!) == originalDay &&
      s == widget.booking['timeSlot'];
  bool available(String s) {
    if (date == null ||
        loading ||
        availability[s]?['available'] != true ||
        ((widget.booking['amountMinor'] as num? ??
                    (widget.booking['price'] as num? ?? 0) * 100) >
                0 &&
            !RegExp(r'^\d').hasMatch(s)))
      return false;
    final start = residentBookingStart({
      'bookingDateKey': key(date!),
      'timeSlot': s,
    }, widget.booking['bookingTimeZone'] as String?);
    return start != null && start.isAfter(DateTime.now());
  }

  @override
  void initState() {
    super.initState();
    final d = DateTime.tryParse(originalDay);
    if (d != null) {
      date = d;
      load(d);
    }
  }

  Future<void> load(DateTime d) async {
    final id = ++request;
    setState(() {
      date = d;
      slot = null;
      loading = true;
      error = '';
      availability = {};
    });
    final ms = DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch;
    try {
      final response = await widget.invoke('getAmenityAvailability', {
        'amenityId': widget.booking['amenityId'],
        'startDateMs': ms,
        'endDateMs': ms,
        'timezoneOffsetMinutes': 0,
        'numberOfPeople': widget.booking['numberOfPeople'] ?? 1,
      });
      final raw = response is Map ? response : response.data;
      if (!mounted || id != request) return;
      final slots = raw['dates']?[key(d)]?['slots'];
      if (slots is! Map) {
        throw StateError('Availability could not be verified. Please retry.');
      }
      setState(() => availability = Map<String, dynamic>.from(slots));
    } catch (e) {
      if (mounted && id == request) {
        setState(
          () => error = e is FirebaseFunctionsException
              ? 'Unable to check slot availability (${e.code}). Please retry.'
              : 'Unable to check slot availability. Please retry.',
        );
      }
    } finally {
      if (mounted && id == request) setState(() => loading = false);
    }
  }

  Future<void> save() async {
    if (saving ||
        loading ||
        date == null ||
        slot == null ||
        current(slot!) ||
        !available(slot!)) {
      return;
    }
    setState(() {
      saving = true;
      error = '';
    });
    try {
      await widget.invoke('rescheduleAmenityBooking', {
        'bookingId': widget.bookingId,
        'dateMs': DateTime.utc(
          date!.year,
          date!.month,
          date!.day,
        ).millisecondsSinceEpoch,
        'timezoneOffsetMinutes': 0,
        'timeSlot': slot,
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(
          () => error = e is FirebaseFunctionsException
              ? e.message ?? e.code
              : e.toString(),
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.booking;
    final price = b['amountMinor'] as num? ?? (b['price'] as num? ?? 0) * 100;
    final expiry = (b['reservationExpiresAt'] as Timestamp?)?.toDate();
    return PopScope(
      canPop: !saving,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .92,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Reschedule booking',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    onPressed: saving ? null : () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                    tooltip: 'Close',
                  ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.amenity['name'] as String? ??
                          b['amenityName'] as String? ??
                          'Facility',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text('Current: ${facilityDayLabel(originalDay)} · ${b['timeSlot'] ?? ''}'),
                    Text(facilityPeopleLabel(b['numberOfPeople'])),
                    const SizedBox(height: 16),
                    IgnorePointer(
                      ignoring: saving,
                      child: CalendarGrid(
                        selectedDate: date,
                        onDateSelected: load,
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      'Time slots',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    if (loading) const LinearProgressIndicator(),
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: (widget.amenity['timeSlots'] as List? ?? [])
                          .whereType<String>()
                          .map((s) {
                            final own = current(s),
                                canSelect = available(s),
                                selected = slot == s;
                            return SizedBox(
                              width: double.infinity,
                              height: 88,
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  alignment: Alignment.centerLeft,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  padding: const EdgeInsets.all(16),
                                  foregroundColor: selected
                                      ? Colors.white
                                      : const Color(0xFF0E4778),
                                  backgroundColor: selected
                                      ? const Color(0xFF0E4778)
                                      : null,
                                ),
                                onPressed: !saving && canSelect && !own
                                    ? () => setState(() => slot = s)
                                    : null,
                                child: Text(
                                  '$s · ${own
                                      ? 'Current reservation'
                                      : loading
                                      ? 'Checking…'
                                      : availability[s]?['available'] is! bool
                                      ? 'Not verified'
                                      : selected
                                      ? 'Selected'
                                      : canSelect
                                      ? 'Available'
                                      : 'Unavailable'}',
                                ),
                              ),
                            );
                          })
                          .toList(),
                    ),
                    if (slot != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Text(
                          'Proposed: ${facilityDayLabel(key(date!))} · $slot',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                    if (price > 0)
                      Text(
                        'Same total price: ${facilityMoney(price)}. Existing payment records remain unchanged.',
                      ),
                    if (b['paymentStatus'] == 'awaiting_payment' &&
                        expiry != null)
                      Text(
                        'Original payment deadline: ${expiry.toLocal()}. Rescheduling does not extend it.',
                      ),
                    if ((b['bookingType'] ?? 'daily') != 'daily')
                      const Text(
                        'The new slot must remain within the original package validity.',
                      ),
                    if (error.isNotEmpty)
                      Text(error, style: const TextStyle(color: Colors.red)),
                    if (error.isNotEmpty && !saving)
                      TextButton(
                        onPressed: date == null ? null : () => load(date!),
                        child: const Text('Refresh availability'),
                      ),
                  ],
                ),
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF0E4778),
                      padding: const EdgeInsets.all(16),
                    ),
                    onPressed: saving || loading || slot == null ? null : save,
                    child: saving
                        ? const Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                              SizedBox(width: 12),
                              Text('Rescheduling booking…'),
                            ],
                          )
                        : const Text('Confirm Rescheduling'),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

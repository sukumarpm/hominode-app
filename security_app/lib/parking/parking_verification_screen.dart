import 'package:flutter/material.dart';
import '../utils/app_colors.dart';
import 'parking_data.dart';
import 'parking_service.dart';
import 'parking_artwork.dart';

class ParkingVerificationScreen extends StatefulWidget {
  const ParkingVerificationScreen({super.key, this.source});
  final Stream<ParkingVerificationData> Function()? source;
  @override
  State<ParkingVerificationScreen> createState() => _ParkingState();
}

class _ParkingState extends State<ParkingVerificationScreen> {
  late Stream<ParkingVerificationData> source;
  String search = '', type = 'All', status = 'All';
  @override
  void initState() {
    super.initState();
    reload();
  }

  void reload() {
    source = widget.source?.call() ?? ParkingVerificationService().watch();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.background,
    appBar: AppBar(
      title: const Text('Parking Verification'),
      actions: [
        IconButton(
          tooltip: 'Refresh',
          onPressed: () => setState(reload),
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: StreamBuilder<ParkingVerificationData>(
      stream: source,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Unable to load permitted parking records.'),
                Text('${snapshot.error}', textAlign: TextAlign.center),
                TextButton(
                  onPressed: () => setState(reload),
                  child: const Text('Retry'),
                ),
              ],
            ),
          );
        }
        if (!snapshot.hasData || snapshot.data!.loading) {
          return const Center(child: CircularProgressIndicator());
        }
        final data = snapshot.data!,
            assigned = data.slots.where((s) => s.assigned).length;
        final slots =
            data.slots
                .where(
                  (s) =>
                      s.matches(search) &&
                      (type == 'All' || s.type == type) &&
                      (status == 'All' ||
                          (s.assigned ? 'Assigned' : 'Unassigned') == status),
                )
                .toList()
              ..sort((a, b) => a.number.compareTo(b.number));
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Wrap(
              spacing: 18,
              runSpacing: 8,
              children: [
                Text('Total: ${data.slots.length}'),
                Text('Assigned: $assigned'),
                Text('Unassigned: ${data.slots.length - assigned}'),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              decoration: const InputDecoration(
                labelText: 'Search vehicle, slot, building or flat',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => search = v),
            ),
            Wrap(
              spacing: 18,
              children: [
                DropdownButton<String>(
                  value: type,
                  items: ['All', 'Car', 'Two Wheeler']
                      .map((v) => DropdownMenuItem(value: v, child: Text('Category: $v')))
                      .toList(),
                  onChanged: (v) => setState(() => type = v!),
                ),
                DropdownButton<String>(
                  value: status,
                  items: ['All', 'Assigned', 'Unassigned']
                      .map((v) => DropdownMenuItem(value: v, child: Text('Status: $v')))
                      .toList(),
                  onChanged: (v) => setState(() => status = v!),
                ),
              ],
            ),
            if (search.trim().isNotEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Exact vehicle registration lookup: ${data.vehicleResult(search)}',
                      ),
                      const Text(
                        'Parking association does not determine gate-entry authorization. No physical occupancy is inferred.',
                      ),
                    ],
                  ),
                ),
              ),
            if (slots.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text('No parking slots match your search.'),
              ),
            ...slots.map(
              (s) => Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ParkingArtwork(
                        vehicle: s.assigned,
                        twoWheeler: s.type == 'Two Wheeler',
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              s.number,
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                            Text(s.assigned ? 'Assigned' : 'Unassigned'),
                            Text(s.type),
                            Text('Building: ${s.building}'),
                            Text('Flat / Unit: ${s.assigned ? s.flat : '—'}'),
                            Text(
                              'Vehicle: ${s.vehicle.isNotEmpty
                                  ? s.vehicle
                                  : s.associated
                                  ? 'Registration unavailable'
                                  : 'Not associated'}',
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                'Read-only verification. Parking allocation is managed by the Community Admin. Vehicle associations are managed by residents.',
              ),
            ),
          ],
        );
      },
    ),
  );
}

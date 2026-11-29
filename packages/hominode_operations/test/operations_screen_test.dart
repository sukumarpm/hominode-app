import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hominode_operations/hominode_operations.dart';

class FakeClient implements OperationsClient {
  FakeClient(
    this.role, {
    this.records = const [],
    this.failLoad = false,
    this.enabled = true,
  });
  final String role;
  final bool enabled;
  final List<Map<String, dynamic>> records;
  final bool failLoad;
  final requests = <Map<String, dynamic>>[];
  Completer<void>? saving;
  @override
  Future<Map<String, dynamic>> context(String communityId) async {
    if (failLoad) throw StateError('denied');
    return {
      'role': role,
      'operationsEnabled': enabled,
      'communityId': communityId,
      'residents': [
        {'id': 'resident', 'name': 'Resident', 'unit': 'A-1'},
      ],
    };
  }

  @override
  Stream<List<Map<String, dynamic>>> watch(
    String communityId,
    String module,
    String role,
    String uid,
  ) => Stream.value(records);
  @override
  Future<void> save(Map<String, dynamic> request) async {
    requests.add(request);
    if (saving != null) await saving!.future;
  }
}

Future<void> open(
  WidgetTester tester,
  FakeClient client, {
  String module = 'parcels',
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: CommunityOperationsScreen(
        communityId: 'C',
        uid: 'staff',
        module: module,
        client: client,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Resident parcels are read only and empty state is real', (
    tester,
  ) async {
    await open(tester, FakeClient('resident'));
    expect(find.text('No records yet.'), findsOneWidget);
    expect(find.text('Log parcel'), findsNothing);
  });
  testWidgets(
    'Admin vehicle registration requires an actual resident and blocks duplicate save',
    (tester) async {
      final client = FakeClient('admin')..saving = Completer<void>();
      await open(tester, client, module: 'vehicles');
      await tester.tap(find.text('Add vehicle'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Registration number'),
        'ABC123',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Vehicle type'),
        'Car',
      );
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pump();
      expect(client.requests.length, 1);
      expect(
        (client.requests.single['fields'] as Map)['residentId'],
        'resident',
      );
      expect(find.text('Saving…'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      client.saving!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Saved successfully.'), findsOneWidget);
    },
  );
  testWidgets(
    'Security collection records collector, version and stable request ID',
    (tester) async {
      final client = FakeClient(
        'security',
        records: [
          {
            'id': 'p',
            'version': 3,
            'courier': 'Courier',
            'status': 'pending',
            'residentName': 'Resident',
            'flatLabel': 'A-1',
          },
        ],
      );
      await open(tester, client);
      await tester.tap(find.text('Mark collected'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'Resident at desk');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(client.requests.single['recordId'], 'p');
      expect(client.requests.single['expectedVersion'], 3);
      expect(
        (client.requests.single['fields'] as Map)['collectedBy'],
        'Resident at desk',
      );
    },
  );
  testWidgets('Collected parcels have no edit or cancellation actions', (
    tester,
  ) async {
    await open(
      tester,
      FakeClient(
        'security',
        records: [
          {'id': 'p', 'courier': 'Courier', 'status': 'collected'},
        ],
      ),
    );
    expect(find.text('Edit'), findsNothing);
    expect(find.text('Cancel entry'), findsNothing);
  });
  testWidgets('Load failure has a retry and no management buttons', (
    tester,
  ) async {
    await open(tester, FakeClient('admin', failLoad: true));
    expect(find.text('Management access could not be loaded.'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Log parcel'), findsNothing);
  });
  testWidgets('Narrow screen parcel correction does not overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await open(tester, FakeClient('admin'));
    await tester.tap(find.text('Log parcel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Required'), findsOneWidget);
  });
  testWidgets(
    'disabled gate hides staff mutations and avoids unsupported Security reads',
    (tester) async {
      final client = FakeClient('security', enabled: false);
      await open(tester, client);
      expect(find.text('Log parcel'), findsNothing);
      expect(
        find.text('Managed vehicle and parcel access is not activated.'),
        findsOneWidget,
      );
      expect(client.requests, isEmpty);
    },
  );
  testWidgets('disabled Admin keeps authorized existing records read only', (
    tester,
  ) async {
    await open(
      tester,
      FakeClient(
        'admin',
        enabled: false,
        records: [
          {'id': 'p', 'courier': 'Existing courier', 'status': 'pending'},
        ],
      ),
    );
    expect(find.text('Existing courier'), findsOneWidget);
    expect(find.text('Log parcel'), findsNothing);
    expect(find.text('Edit'), findsNothing);
  });
}

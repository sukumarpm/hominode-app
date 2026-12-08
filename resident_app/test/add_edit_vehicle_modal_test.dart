import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:image_picker/image_picker.dart';
import 'package:hominode_storage/hominode_storage.dart';
import 'package:resident_app/src/services/firebase_image_upload_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/src/modals/add_edit_vehicle_modal.dart';
import 'package:resident_app/src/models/vehicle.dart';

class _Picker extends ImagePicker {
  _Picker(this.file);
  final XFile file;
  @override
  Future<XFile?> pickImage({required ImageSource source, double? maxWidth,
    double? maxHeight, int? imageQuality, CameraDevice preferredCameraDevice = CameraDevice.rear,
    bool requestFullMetadata = true}) async => file;
}

class _Uploads extends FirebaseImageUploadService {
  int calls = 0;
  bool fail = false;
  String? resource;
  @override
  Future<StorageImageAsset> upload({required String feature, required String resourceId,
    required String contentType, required Uint8List bytes,
    void Function(StorageImageAsset)? onReserved, void Function()? onStored}) async {
    calls++;
    resource = resourceId;
    if (fail) throw StateError('Upload denied');
    expect(feature, 'vehicles');
    expect(contentType, 'image/png');
    expect(bytes, isNotEmpty);
    return StorageImageAsset.fromMap({
      'assetId': 'a1111111-1111-4111-8111-111111111111', 'provider': 'firebase',
      'bucket': 'demo-images.appspot.com', 'communityId': 'A', 'ownerId': 'r',
      'feature': feature, 'resourceId': resourceId, 'contentType': contentType,
      'size': bytes.length, 'state': 'ready', 'generation': '9', 'sha256': 'a' * 64,
      'storagePath': 'private_images/A/r/vehicles/a1111111-1111-4111-8111-111111111111.png',
    });
  }
}

void main() {
  testWidgets('uploads the selected photo before saving and retries failed uploads', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vehicle-photo-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/car.png')..writeAsBytesSync(base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aD1sAAAAASUVORK5CYII='));
    final uploads = _Uploads()..fail = true;
    Vehicle? saved;
    await _openModal(tester, imageUploads: uploads, imagePicker: _Picker(XFile(file.path)), onSave: (v) => saved = v);
    await tester.enterText(find.byType(TextField).at(0), 'Car');
    await tester.enterText(find.byType(TextField).at(1), 'PHOTO123');
    await tester.ensureVisible(find.text('Upload photo'));
    await tester.tap(find.text('Upload photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Gallery'));
    await tester.pumpAndSettle();
    final button = find.widgetWithText(ElevatedButton, 'Add Vehicle');
    await tester.ensureVisible(button);
    await tester.runAsync(() async {
      await tester.tap(button);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(saved, isNull);
    expect(uploads.calls, 1);
    expect(find.textContaining('Unable to save vehicle'), findsOneWidget);
    uploads.fail = false;
    await tester.runAsync(() async {
      await tester.tap(button);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    // File I/O runs on the real event loop; the dialog's reverse animation
    // runs on the widget clock. Advance both before waiting for it to close.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(uploads.calls, 2);
    expect(saved?.id, uploads.resource);
    expect(saved?.photoUrl, 'hominode-image:a1111111-1111-4111-8111-111111111111');
    expect(saved?.photoUrl, isNot(file.path));
  });

  testWidgets('editing preserves an existing private photo without uploading', (tester) async {
    Vehicle? saved;
    final uploads = _Uploads();
    const reference = 'hominode-image:a1111111-1111-4111-8111-111111111111';
    await _openModal(tester, imageUploads: uploads,
      vehicle: Vehicle(id: 'v1', name: 'Car', type: 'Car', plateNumber: 'OLD123', color: 'N/A', photoUrl: reference),
      onSave: (v) => saved = v);
    final button = find.widgetWithText(ElevatedButton, 'Update Vehicle');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(saved?.photoUrl, reference);
    expect(uploads.calls, 0);
  });

  testWidgets('waits for persistence and keeps failed saves open', (tester) async {
    final saving = Completer<void>();
    await _openModal(tester, onSave: (_) => saving.future,
      vehicle: Vehicle(id: 'v1', name: 'Car', type: 'Car', plateNumber: 'OLD123', color: 'N/A'));
    final button = find.widgetWithText(ElevatedButton, 'Update Vehicle');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    expect(find.byType(AddEditVehicleModal), findsOneWidget);
    saving.completeError(StateError('Write denied'));
    await tester.pumpAndSettle();
    expect(find.byType(AddEditVehicleModal), findsOneWidget);
    expect(find.textContaining('Write denied'), findsOneWidget);
    expect(tester.widget<ElevatedButton>(button).onPressed, isNotNull);
  });

  testWidgets('registers without a photo or manual parking slot', (
    tester,
  ) async {
    Vehicle? saved;
    await _openModal(tester, onSave: (v) => saved = v);
    expect(find.text('Parking Slot'), findsNothing);
    final button = find.widgetWithText(ElevatedButton, 'Add Vehicle');
    expect(tester.widget<ElevatedButton>(button).onPressed, isNull);
    await tester.enterText(find.byType(TextField).at(0), 'Car');
    await tester.enterText(find.byType(TextField).at(1), 'TN 01 AB 1234');
    await tester.pump();
    expect(tester.widget<ElevatedButton>(button).onPressed, isNotNull);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(saved?.plateNumber, 'TN 01 AB 1234');
    expect(saved?.photoUrl, isNull);
    expect(saved?.color, 'N/A');
    expect(tester.takeException(), isNull);
  });

  testWidgets('edits without photo and preserves stored legacy value', (
    tester,
  ) async {
    Vehicle? saved;
    await _openModal(
      tester,
      vehicle: Vehicle(
        id: 'v1',
        name: 'City',
        type: 'Car',
        plateNumber: 'TN123',
        color: 'Legacy A-101',
      ),
      onSave: (v) => saved = v,
    );
    expect(find.text('Parking Slot'), findsNothing);
    await tester.enterText(find.byType(TextField).at(2), 'Honda City');
    final button = find.widgetWithText(ElevatedButton, 'Update Vehicle');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(saved?.id, 'v1');
    expect(saved?.name, 'Honda City');
    expect(saved?.color, 'Legacy A-101');
    expect(saved?.photoUrl, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'submit remains reachable on small screen with keyboard and safe area',
    (tester) async {
      Vehicle? saved;
      await _openModal(
        tester,
        onSave: (v) => saved = v,
        size: const Size(320, 568),
        keyboardHeight: 220,
      );
      await tester.enterText(find.byType(TextField).at(0), 'Bike');
      await tester.enterText(find.byType(TextField).at(1), 'BIKE123');
      await tester.pump();
      final button = find.widgetWithText(ElevatedButton, 'Add Vehicle');
      await tester.dragUntilVisible(
        button,
        find.byType(SingleChildScrollView),
        const Offset(0, -100),
      );
      await tester.pumpAndSettle();
      final rect = tester.getRect(button);
      expect(rect.top, greaterThanOrEqualTo(24));
      expect(rect.bottom, lessThanOrEqualTo(568 - 220 - 20));
      await tester.tap(button);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(saved?.plateNumber, 'BIKE123');
      expect(tester.takeException(), isNull);
    },
  );
}

Future<void> _openModal(
  WidgetTester tester, {
  Vehicle? vehicle,
  required FutureOr<void> Function(Vehicle) onSave,
  FirebaseImageUploadService? imageUploads,
  ImagePicker? imagePicker,
  Size size = const Size(390, 844),
  double keyboardHeight = 0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ScreenUtilInit(
      designSize: const Size(390, 844),
      builder: (_, __) => MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: const EdgeInsets.only(top: 24, bottom: 20),
            viewInsets: EdgeInsets.only(bottom: keyboardHeight),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => AddEditVehicleModal.show(
                context,
                vehicle: vehicle,
                onSave: onSave,
                imageUploads: imageUploads,
                imagePicker: imagePicker,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

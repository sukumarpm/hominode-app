import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/receipt_screen.dart';

import 'receipt_branding_test.dart' as fixture;

void main() {
  const files = MethodChannel('hominode/files');
  const printing = MethodChannel('net.nfet.printing');
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(files, null);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(printing, null);
  });

  Future<void> openReceipt(WidgetTester tester) async {
    await tester.pumpWidget(
      fixture.app(
        Builder(
          builder: (context) {
            return Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ReceiptScreen(receipt: fixture.receipt()),
                  ),
                ),
                child: const Text('Payment History'),
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('Payment History'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Download PDF'));
    await tester.pumpAndSettle();
  }

  testWidgets('Android repeated downloads preserve PDF bytes and receipt route', (
    tester,
  ) async {
    final writes = <Uint8List>[];
    var printCalls = 0;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(printing, (
      _,
    ) async {
      printCalls++;
      return true;
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(files, (
      call,
    ) async {
      expect(call.method, 'savePdfToDownloads');
      expect(call.arguments['filename'], 'receipt_HOMINODE-V2-tx-123.pdf');
      writes.add(call.arguments['bytes'] as Uint8List);
      return 'Downloads/receipt_HOMINODE-V2-tx-123${writes.length == 1 ? '' : ' (1)'}.pdf';
    });
    await openReceipt(tester);
    // Finish the existing background PDF generation before downloading.
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text('Download PDF'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Receipt saved: Downloads/receipt_'),
        findsOneWidget,
      );
      expect(find.byType(ReceiptScreen), findsOneWidget);
    }
    expect(writes, hasLength(2));
    expect(writes.last, orderedEquals(writes.first));
    expect(String.fromCharCodes(writes.first.take(5)), '%PDF-');
    expect(
      String.fromCharCodes(writes.first.skip(writes.first.length - 20)),
      contains('%%EOF'),
    );
    expect(printCalls, 0);
    await tester.tap(find.byIcon(Icons.arrow_back_ios));
    await tester.pumpAndSettle();
    expect(find.text('Payment History'), findsOneWidget);
    expect(find.byType(ReceiptScreen), findsNothing);
  });

  for (final failure in [false, true]) {
    testWidgets(
      'Android ${failure ? 'failure' : 'cancellation'} stays on receipt and allows retry',
      (tester) async {
        var attempts = 0;
        binding.defaultBinaryMessenger.setMockMethodCallHandler(files, (
          _,
        ) async {
          attempts++;
          if (attempts > 1) return 'Downloads/retry.pdf';
          if (failure) {
            throw PlatformException(
              code: 'SAVE_FAILED',
              message: 'private detail',
            );
          }
          return null;
        });
        await openReceipt(tester);
        await tester.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 300)),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Download PDF'));
        await tester.pumpAndSettle();
        expect(
          find.text(
            failure
                ? 'Unable to save receipt. Please try again.'
                : 'Receipt save cancelled.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('private detail'), findsNothing);
        expect(find.byType(ReceiptScreen), findsOneWidget);
        await tester.tap(find.text('Download PDF'));
        await tester.pumpAndSettle();
        expect(attempts, 2);
        expect(find.byType(ReceiptScreen), findsOneWidget);
      },
    );
  }

  testWidgets('download disabled while native save is pending', (tester) async {
    final result = Completer<String?>();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      files,
      (_) => result.future,
    );
    await openReceipt(tester);
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download PDF'));
    await tester.pump();
    expect(
      tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
      isNull,
    );
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Print'))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Share'))
          .onPressed,
      isNull,
    );
    result.complete('Downloads/receipt.pdf');
    await tester.pumpAndSettle();
    expect(find.text('Download PDF'), findsOneWidget);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final outcome in ['success', 'cancelled', 'error']) {
      testWidgets(
        '${platform.name} printing $outcome preserves the receipt and permits retry',
        (tester) async {
          var calls = 0;
          binding.defaultBinaryMessenger.setMockMethodCallHandler(printing, (
            call,
          ) async {
            if (call.method != 'printPdf') return true;
            calls++;
            if (outcome == 'error') {
              throw PlatformException(code: 'PRINT_FAILED');
            }
            binding.channelBuffers.push(
              printing.name,
              const StandardMethodCodec().encodeMethodCall(
                MethodCall('onCompleted', {
                  'job': call.arguments['job'],
                  'completed': outcome == 'success',
                }),
              ),
              (_) {},
            );
            return 1;
          });
          await openReceipt(tester);
          debugDefaultTargetPlatformOverride = platform;
          await tester.runAsync(
            () async => Future<void>.delayed(const Duration(milliseconds: 300)),
          );
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Print'));
          await tester.tap(find.text('Print'));
          await tester.pumpAndSettle();
          expect(calls, 1);
          expect(find.byType(ReceiptScreen), findsOneWidget);
          expect(
            tester
                .widget<TextButton>(find.widgetWithText(TextButton, 'Print'))
                .onPressed,
            isNotNull,
          );
          expect(
            find.text('Unable to print receipt. Please try again.'),
            outcome == 'error' ? findsOneWidget : findsNothing,
          );
          expect(tester.takeException(), isNull);
          debugDefaultTargetPlatformOverride = null;
        },
      );
    }
  }

  for (final cancelled in [false, true]) {
    testWidgets(
      'iOS share and save ${cancelled ? "cancelled" : "successful"} results preserve PDF bytes',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        final directory = await tester.runAsync(
          () => Directory.systemTemp.createTemp('receipt-share-result-test'),
        );
        addTearDown(
          () => tester.runAsync(() => directory!.delete(recursive: true)),
        );
        const paths = MethodChannel('plugins.flutter.io/path_provider');
        const share = MethodChannel('dev.fluttercommunity.plus/share');
        binding.defaultBinaryMessenger.setMockMethodCallHandler(
          paths,
          (_) async => directory!.path,
        );
        addTearDown(
          () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
            paths,
            null,
          ),
        );
        addTearDown(
          () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
            share,
            null,
          ),
        );
        binding.defaultBinaryMessenger.setMockMethodCallHandler(
          files,
          (_) async => fail('Android save invoked for iOS'),
        );
        var calls = 0;
        binding.defaultBinaryMessenger.setMockMethodCallHandler(share, (
          call,
        ) async {
          calls++;
          expect(call.method, 'share');
          expect(call.arguments['mimeTypes'], ['application/pdf']);
          return cancelled ? '' : 'com.apple.UIKit.activity.SaveToFiles';
        });
        final bytes = Uint8List.fromList([37, 80, 68, 70, 45]);
        await tester.runAsync(() async {
          final shared = await sharePdf(bytes, 'shared.pdf');
          expect(shared.status.name, cancelled ? 'dismissed' : 'success');
          final saved = await saveReceiptPdf(bytes, 'saved.pdf');
          expect(saved, cancelled ? isNull : 'saved.pdf');
          expect(
            await File('${directory!.path}/shared.pdf').readAsBytes(),
            bytes,
          );
          expect(
            await File('${directory.path}/saved.pdf').readAsBytes(),
            bytes,
          );
        });
        debugDefaultTargetPlatformOverride = null;
        expect(calls, 2);
      },
    );
  }

  testWidgets(
    'leaving the receipt while save completes does not update disposed state',
    (tester) async {
      final result = Completer<String?>();
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        files,
        (_) => result.future,
      );
      await openReceipt(tester);
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Download PDF'));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.arrow_back_ios));
      await tester.pumpAndSettle();
      result.complete(null);
      await tester.pumpAndSettle();
      expect(find.byType(ReceiptScreen), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('iOS save uses native share sheet and never Android storage', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final directory = await tester.runAsync(
      () async => Directory.systemTemp.createTemp('receipt-share-test'),
    );
    addTearDown(
      () => tester.runAsync(() => directory!.delete(recursive: true)),
    );
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    const share = MethodChannel('dev.fluttercommunity.plus/share');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      paths,
      (_) async => directory!.path,
    );
    addTearDown(
      () =>
          binding.defaultBinaryMessenger.setMockMethodCallHandler(paths, null),
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      files,
      (_) async => fail('Android storage invoked on iOS'),
    );
    var shares = 0;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(share, (
      call,
    ) async {
      shares++;
      expect(call.method, 'share');
      expect(call.arguments['mimeTypes'], ['application/pdf']);
      return 'com.apple.UIKit.activity.SaveToFiles';
    });
    addTearDown(
      () =>
          binding.defaultBinaryMessenger.setMockMethodCallHandler(share, null),
    );
    final bytes = Uint8List.fromList([37, 80, 68, 70, 45]);
    final result = await tester.runAsync(
      () => saveReceiptPdf(bytes, 'receipt.pdf'),
    );
    debugDefaultTargetPlatformOverride = null;
    expect(result, 'receipt.pdf');
    expect(shares, 1);
    final saved = await tester.runAsync(
      () => File('${directory!.path}/receipt.pdf').readAsBytes(),
    );
    expect(saved, bytes);
  });
}

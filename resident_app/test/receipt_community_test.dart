import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/receipt_screen.dart';
import 'package:resident_app/src/utils/bill_reference.dart';

import 'receipt_branding_test.dart' as fixture;

String pdfDrawingCommands(Uint8List bytes) {
  final streams =
      RegExp(
            r'/Filter\s*/FlateDecode[^>]*>>\s*stream\r?\n(.*?)\r?\nendstream',
            dotAll: true,
          )
          .allMatches(latin1.decode(bytes))
          .map((match) {
            return latin1.decode(zlib.decode(latin1.encode(match[1]!)));
          })
          .where((stream) => stream.contains('BT /F'))
          .join('\n');
  return RegExp(
    r'\[\((.*?)\)\]TJ',
    dotAll: true,
  ).allMatches(streams).map((match) => match[1]!).join(' ');
}

void expectPdfIssuer(Uint8List bytes, String name) {
  final text = pdfDrawingCommands(bytes);
  // Text runs follow drawing order: heading, Community detail, then footer.
  expect(
    RegExp(RegExp.escape(name)).allMatches(text),
    hasLength(name == 'Community' ? 4 : 3),
  );
  expect(text, startsWith('$name Payment Receipt'));
  expect(text, contains('Community $name'));
  expect(
    text.lastIndexOf(name),
    greaterThan(text.indexOf('Description Amount')),
  );
  expect(text, contains('Powered by HOMINODE'));
}

Receipt billReceipt(String id, {String? name}) => Receipt.fromBill({
  'id': 'bill-123',
  'transactionId': '3NaRfTHVBGT6WGu5Nk2H',
  'communityId': id,
  if (name != null) 'communityName': name,
  'amount': 1250,
  'Maintenance': 1250,
  'paymentMethod': 'upi',
  'month': 'November 2026',
});

void main() {
  const files = MethodChannel('hominode/files');
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final writes = <Uint8List>[];

  setUp(() {
    writes.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(files, (
      call,
    ) async {
      writes.add(call.arguments['bytes'] as Uint8List);
      return 'Downloads/receipt.pdf';
    });
  });
  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(files, null);
  });

  Future<void> download(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Download PDF'));
    await tester.tap(find.text('Download PDF'));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
  }

  test('fromBill retains issuer identity and short bill reference', () {
    final receipt = billReceipt('receipt-community', name: '  Lake Homes  ');
    expect(receipt.communityId, 'receipt-community');
    expect(receipt.societyName, 'Lake Homes');
    expect(receipt.billReferences, [billDisplayReference('bill-123')]);
    expect(receipt.totalAmount, 1250);
    expect(receipt.transactionId, '3NaRfTHVBGT6WGu5Nk2H');
    expect(receipt.paymentMethod, 'UPI');
  });

  testWidgets(
    'download waits for receipt-scoped issuer, then reuses correct bytes',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 812);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final details = Completer<Map<String, dynamic>?>();
      await tester.pumpWidget(
        fixture.app(
          ReceiptScreen(
            receipt: billReceipt('receipt-community'),
            communityLoader: (id) {
              expect(id, 'receipt-community');
              return details.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Download PDF'));
      await tester.tap(find.text('Download PDF'));
      await tester.pump();
      expect(writes, isEmpty);
      details.complete({'name': '  Green Wave Residences  '});
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pumpAndSettle();
      expect(writes, hasLength(1));
      expectPdfIssuer(writes.single, 'Green Wave Residences');
      final commands = pdfDrawingCommands(writes.single);
      expect(commands, contains('INR 1250.00'));
      expect(commands, contains(billDisplayReference('bill-123')));
      expect(commands, contains('3NaRfTHVBGT6WGu5Nk2H'));
      expect(commands, contains('UPI'));
      await download(tester);
      expect(writes.last, orderedEquals(writes.first));
    },
  );

  testWidgets(
    'receipt replacement invalidates PDF cache and ignores old lookup',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 812);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final oldDetails = Completer<Map<String, dynamic>?>();
      Future<Map<String, dynamic>?> loader(String id) async {
        if (id == 'old-community') return oldDetails.future;
        expect(id, 'new-community');
        return {
          'name': '',
          'displayName': '  Lake Homes  ',
          'communityName': 'Wrong Alias',
        };
      }

      await tester.pumpWidget(
        fixture.app(
          ReceiptScreen(
            receipt: billReceipt('cached-community', name: 'Cached Homes'),
            communityLoader: (_) async => {'name': 'Cached Homes'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await download(tester);
      expectPdfIssuer(writes.single, 'Cached Homes');
      await tester.pumpWidget(
        fixture.app(
          ReceiptScreen(
            receipt: billReceipt('old-community'),
            communityLoader: loader,
          ),
        ),
      );
      await tester.pump();
      await tester.pumpWidget(
        fixture.app(
          ReceiptScreen(
            receipt: billReceipt('new-community'),
            communityLoader: loader,
          ),
        ),
      );
      await tester.pumpAndSettle();
      oldDetails.complete({'name': 'Wrong Community'});
      await tester.pumpAndSettle();
      await download(tester);
      expectPdfIssuer(writes.last, 'Lake Homes');
      expect(pdfDrawingCommands(writes.last), isNot(contains('Cached Homes')));
      expect(
        pdfDrawingCommands(writes.last),
        isNot(contains('Wrong Community')),
      );
    },
  );

  testWidgets('missing receipt scope never looks up another community', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    var lookups = 0;
    await tester.pumpWidget(
      fixture.app(
        ReceiptScreen(
          receipt: billReceipt(''),
          communityLoader: (_) async {
            lookups++;
            return {'name': 'Wrong Community'};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await download(tester);
    expect(lookups, 0);
    expectPdfIssuer(writes.single, 'Community');
  });
}

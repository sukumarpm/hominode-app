import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/src/services/resident_direct_upi_service.dart';
import 'package:resident_app/src/utils/ios_upi_app.dart';
import 'package:resident_app/src/widgets/direct_upi_payment_card.dart';

import 'localization_test_app.dart';

final _genericUri = Uri(
  scheme: 'upi',
  host: 'pay',
  queryParameters: {
    'pa': 'community+123@upi',
    'pn': 'Green Wave Residences',
    'am': '1.00',
    'cu': 'INR',
    'tn': 'HN Bill abc123',
  },
);

final _preparation = DirectUpiPaymentPreparation(
  billId: 'bill-123',
  communityId: 'GREEN-WAVE',
  amount: 1,
  vpa: 'community+123@upi',
  payeeName: 'Green Wave Residences',
  paymentUri: _genericUri,
);

Widget _app({
  required Future<bool> Function(Uri) canLaunch,
  required Future<bool> Function(Uri) launch,
  Future<void> Function()? submitProof,
}) => withEnglishLocalization(
  (context) => localizedMaterialApp(
    context,
    home: Scaffold(
      body: DirectUpiPaymentCard(
        billId: 'bill-123',
        isIosOverride: true,
        canLaunchPaymentApp: canLaunch,
        preparePayment: (_, _, _) async => _preparation,
        launchPayment: launch,
        onSubmitProof: submitProof ?? () async {},
      ),
    ),
  ),
);

void main() {
  setUpAll(initializeTestLocalization);

  test('iOS provider URIs preserve every prepared payment parameter', () {
    for (final app in IosUpiApp.values) {
      final selected = app.paymentUri(_genericUri);
      expect(selected.queryParameters, _genericUri.queryParameters);
      expect(selected.queryParameters['pa'], 'community+123@upi');
      expect(selected.queryParameters['pn'], 'Green Wave Residences');
      expect(selected.queryParameters['am'], '1.00');
      expect(selected.queryParameters['tn'], 'HN Bill abc123');
    }
    expect(
      IosUpiApp.googlePay.paymentUri(_genericUri).toString(),
      startsWith('gpay://upi/pay?'),
    );
    expect(
      IosUpiApp.phonePe.paymentUri(_genericUri).toString(),
      startsWith('phonepe://pay?'),
    );
    expect(
      IosUpiApp.paytm.paymentUri(_genericUri).toString(),
      startsWith('paytmmp://pay?'),
    );
  });

  test('does not accept an unrelated URL as a prepared UPI link', () {
    expect(
      () => IosUpiApp.googlePay.paymentUri(Uri.parse('https://example.com')),
      throwsArgumentError,
    );
  });

  testWidgets('lets iPhone resident choose Google Pay without reporting payment', (
    tester,
  ) async {
    final launched = <Uri>[];
    var submitted = 0;
    await tester.pumpWidget(
      _app(
        canLaunch: (uri) async => uri.scheme == 'gpay',
        launch: (uri) async {
          launched.add(uri);
          return true;
        },
        submitProof: () async => submitted++,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Pay via UPI'));
    await tester.pumpAndSettle();
    expect(find.text('Choose UPI app'), findsOneWidget);
    expect(find.text('Google Pay'), findsOneWidget);
    expect(find.text('PhonePe'), findsNothing);
    expect(find.text('Paytm'), findsNothing);
    expect(launched, isEmpty);

    await tester.tap(find.text('Google Pay'));
    await tester.pumpAndSettle();
    expect(launched, hasLength(1));
    expect(launched.single.scheme, 'gpay');
    expect(launched.single.queryParameters, _genericUri.queryParameters);
    expect(find.text('Check your UPI payment'), findsOneWidget);
    expect(submitted, 0);
    await tester.tap(find.text('Not paid / Check later'));
    await tester.pumpAndSettle();
    expect(submitted, 0);
  });

  testWidgets('lets iPhone resident use PhonePe when it is installed', (
    tester,
  ) async {
    Uri? launched;
    await tester.pumpWidget(
      _app(
        canLaunch: (uri) async => uri.scheme == 'phonepe',
        launch: (uri) async {
          launched = uri;
          return true;
        },
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pay via UPI'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('PhonePe'));
    await tester.pumpAndSettle();
    expect(launched?.toString(), startsWith('phonepe://pay?'));
    expect(launched?.queryParameters, _genericUri.queryParameters);
  });

  testWidgets('cancelling iOS app picker never launches or reports payment', (
    tester,
  ) async {
    var launches = 0;
    var reports = 0;
    await tester.pumpWidget(
      _app(
        canLaunch: (_) async => true,
        launch: (_) async {
          launches++;
          return true;
        },
        submitProof: () async => reports++,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pay via UPI'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(launches, 0);
    expect(reports, 0);
    expect(find.text('Check your UPI payment'), findsNothing);
  });

  testWidgets('generic default remains available with no detected apps', (
    tester,
  ) async {
    Uri? launched;
    await tester.pumpWidget(
      _app(
        canLaunch: (_) async => false,
        launch: (uri) async {
          launched = uri;
          return true;
        },
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pay via UPI'));
    await tester.pumpAndSettle();
    expect(find.text('Google Pay'), findsNothing);
    expect(find.text('Other UPI app (iPhone default)'), findsOneWidget);
    await tester.tap(find.text('Other UPI app (iPhone default)'));
    await tester.pumpAndSettle();
    expect(launched, _genericUri);
  });

  testWidgets('retry reuses selected provider after deduction warning', (
    tester,
  ) async {
    final launched = <Uri>[];
    await tester.pumpWidget(
      _app(
        canLaunch: (uri) async => uri.scheme == 'gpay',
        launch: (uri) async {
          launched.add(uri);
          return true;
        },
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pay via UPI'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Google Pay'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Retry payment'));
    await tester.pumpAndSettle();
    expect(find.text('Check deduction before retrying'), findsOneWidget);
    await tester.tap(find.text('I checked — retry UPI'));
    await tester.pumpAndSettle();

    expect(launched, hasLength(2));
    expect(launched[0].scheme, 'gpay');
    expect(launched[1], launched[0]);
    await tester.tap(find.text('Not paid / Check later'));
    await tester.pumpAndSettle();
  });

  testWidgets('iOS failed app launch retains safe manual fallback', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        canLaunch: (uri) async => uri.scheme == 'gpay',
        launch: (_) async => false,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pay via UPI'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Google Pay'));
    await tester.pumpAndSettle();
    expect(find.text('Unable to open a UPI app automatically.'), findsOneWidget);
    expect(find.text('community+123@upi'), findsOneWidget);
    expect(find.text('₹1.00'), findsOneWidget);
  });
}

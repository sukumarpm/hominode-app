import 'dart:async';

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
  bool isIos = true,
  PrepareDirectUpiPayment? prepare,
}) => withEnglishLocalization(
  (context) => localizedMaterialApp(
    context,
    home: Scaffold(
      body: DirectUpiPaymentCard(
        billId: 'bill-123',
        isIosOverride: isIos,
        canLaunchPaymentApp: canLaunch,
        preparePayment: prepare ?? (_, _, _) async => _preparation,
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

  test(
    'preserves the exact encoded query without inventing transaction identifiers',
    () {
      final original = Uri.parse(
        'upi://pay?pa=community%2B123%40upi&pn=Green%20Wave%20%26%20Co&am=0.29&cu=INR&tn=HN%20Bill%20a1%2Fb2&tag=a&tag=b',
      );
      for (final app in IosUpiApp.values) {
        final selected = app.paymentUri(original);
        expect(selected.query, original.query);
        expect(selected.queryParametersAll, original.queryParametersAll);
        expect(selected.queryParameters.keys, isNot(contains('tr')));
        expect(selected.queryParameters.keys, isNot(contains('transactionId')));
        expect(
          selected.queryParameters.keys,
          isNot(contains('bankCreditReference')),
        );
        final withExistingReference = original.replace(
          query: '${original.query}&tr=provided-reference',
        );
        expect(
          app.paymentUri(withExistingReference).query,
          withExistingReference.query,
        );
      }
    },
  );

  testWidgets(
    'Paytm availability requires explicit selection before launching',
    (tester) async {
      final queried = <Uri>[];
      final launched = <Uri>[];
      var reports = 0;
      await tester.pumpWidget(
        _app(
          canLaunch: (uri) async {
            queried.add(uri);
            return uri.scheme == 'paytmmp';
          },
          launch: (uri) async {
            launched.add(uri);
            return true;
          },
          submitProof: () async => reports++,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pay via UPI'));
      await tester.pumpAndSettle();
      expect(queried.map((uri) => uri.scheme), ['gpay', 'phonepe', 'paytmmp']);
      expect(find.text('Paytm'), findsOneWidget);
      expect(find.text('Google Pay'), findsNothing);
      expect(find.text('PhonePe'), findsNothing);
      expect(launched, isEmpty);
      expect(reports, 0);
      await tester.tap(find.text('Paytm'));
      await tester.pumpAndSettle();
      expect(launched.single.toString(), startsWith('paytmmp://pay?'));
      expect(launched.single.query, _genericUri.query);
      expect(reports, 0);
      await tester.tap(find.text('Not paid / Check later'));
      await tester.pumpAndSettle();
      expect(reports, 0);
    },
  );

  for (final allFail in [false, true]) {
    testWidgets(
      'availability errors preserve ${allFail ? 'generic fallback' : 'other installed providers'}',
      (tester) async {
        var launches = 0;
        var reports = 0;
        await tester.pumpWidget(
          _app(
            canLaunch: (uri) async {
              if (allFail || uri.scheme == 'gpay') {
                throw StateError('native query failed');
              }
              return uri.scheme == 'phonepe';
            },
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
        expect(find.text('Google Pay'), findsNothing);
        expect(find.text('PhonePe'), allFail ? findsNothing : findsOneWidget);
        expect(find.byKey(const ValueKey('ios-upi-default')), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(launches, 0);
        expect(reports, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'disposal during availability detection cannot open a picker or launch',
    (tester) async {
      final query = Completer<bool>();
      var queries = 0;
      var launches = 0;
      var reports = 0;
      await tester.pumpWidget(
        _app(
          canLaunch: (_) {
            queries++;
            return query.future;
          },
          launch: (_) async {
            launches++;
            return true;
          },
          submitProof: () async => reports++,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pay via UPI'));
      await tester.pump();
      expect(queries, 1);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      query.complete(true);
      await tester.pumpAndSettle();
      expect(queries, 1);
      expect(launches, 0);
      expect(reports, 0);
      expect(find.text('Choose UPI app'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('disposal while choosing cannot launch or report a payment', (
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
    expect(find.text('Choose UPI app'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(launches, 0);
    expect(reports, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'repeated taps preserve one preparation and stop the spinner while choosing',
    (tester) async {
      final prepared = Completer<DirectUpiPaymentPreparation>();
      var preparations = 0;
      var queries = 0;
      var launches = 0;
      var reports = 0;
      await tester.pumpWidget(
        _app(
          prepare: (_, _, _) {
            preparations++;
            return prepared.future;
          },
          canLaunch: (_) async {
            queries++;
            return true;
          },
          launch: (_) async {
            launches++;
            return true;
          },
          submitProof: () async => reports++,
        ),
      );
      await tester.pumpAndSettle();
      final press = tester
          .widget<ElevatedButton>(find.byType(ElevatedButton))
          .onPressed!;
      press();
      press();
      await tester.pump();
      expect(preparations, 1);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(
        tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull,
      );
      prepared.complete(_preparation);
      await tester.pumpAndSettle();
      expect(find.text('Choose UPI app'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
        tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull,
      );
      expect(
        tester
            .widget<TextButton>(
              find.widgetWithText(
                TextButton,
                'Already paid? Submit payment proof',
              ),
            )
            .onPressed,
        isNull,
      );
      press();
      await tester.pumpAndSettle();
      expect(preparations, 1);
      expect(queries, 3);
      expect(launches, 0);
      expect(reports, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNotNull,
      );
    },
  );

  for (final barrier in [false, true]) {
    testWidgets(
      '${barrier ? 'barrier dismissal' : 'picker cancellation'} allows a fresh attempt without reporting',
      (tester) async {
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
        if (barrier) {
          await tester.tapAt(const Offset(5, 5));
        } else {
          await tester.tap(find.text('Cancel'));
        }
        await tester.pumpAndSettle();
        expect(find.text('Choose UPI app'), findsNothing);
        await tester.tap(find.text('Pay via UPI'));
        await tester.pumpAndSettle();
        expect(find.text('Choose UPI app'), findsOneWidget);
        expect(find.text('Check deduction before retrying'), findsNothing);
        expect(launches, 0);
        expect(reports, 0);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets('cancelling a retry never relaunches or submits a payment', (
    tester,
  ) async {
    var preparations = 0;
    var launches = 0;
    var reports = 0;
    await tester.pumpWidget(
      _app(
        prepare: (_, _, _) async {
          preparations++;
          return _preparation;
        },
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
    await tester.tap(find.text('Google Pay'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry payment'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Do not retry'));
    await tester.pumpAndSettle();
    expect(find.text('Check your UPI payment'), findsOneWidget);
    await tester.tap(find.text('Not paid / Check later'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pay via UPI'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Do not retry'));
    await tester.pumpAndSettle();
    expect(preparations, 1);
    expect(launches, 1);
    expect(reports, 0);
    expect(find.text('Choose UPI app'), findsNothing);
  });

  testWidgets(
    'Android path bypasses the picker and launches the unchanged generic URI',
    (tester) async {
      final launched = <Uri>[];
      var reports = 0;
      await tester.pumpWidget(
        _app(
          isIos: false,
          canLaunch: (_) async => fail('Android must not probe iOS apps'),
          launch: (uri) async {
            launched.add(uri);
            return true;
          },
          submitProof: () async => reports++,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pay via UPI'));
      await tester.pumpAndSettle();
      expect(find.text('Choose UPI app'), findsNothing);
      expect(launched.single, _genericUri);
      expect(launched.single.toString(), startsWith('upi://pay?'));
      expect(reports, 0);
      await tester.tap(find.text('Not paid / Check later'));
      await tester.pumpAndSettle();
      expect(reports, 0);
    },
  );

  testWidgets(
    'lets iPhone resident choose Google Pay without reporting payment',
    (tester) async {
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
    },
  );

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
    expect(
      find.text('Unable to open a UPI app automatically.'),
      findsOneWidget,
    );
    expect(find.text('community+123@upi'), findsOneWidget);
    expect(find.text('₹1.00'), findsOneWidget);
  });
}

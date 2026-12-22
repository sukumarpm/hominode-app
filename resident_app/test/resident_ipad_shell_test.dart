import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/src/widgets/resident_ipad_shell.dart';

void main() {
  test('desktop shell is limited to native iOS tablet windows', () {
    bool uses(Size size, TargetPlatform platform, {bool web = false}) =>
        usesResidentIpadLayout(size, platform: platform, isWeb: web);

    expect(uses(const Size(1032, 1376), TargetPlatform.iOS), isTrue);
    expect(uses(const Size(1376, 1032), TargetPlatform.iOS), isTrue);
    expect(uses(const Size(744, 1133), TargetPlatform.iOS), isTrue);
    expect(uses(const Size(390, 844), TargetPlatform.iOS), isFalse);
    expect(uses(const Size(844, 390), TargetPlatform.iOS), isFalse);
    expect(uses(const Size(500, 1376), TargetPlatform.iOS), isFalse);
    expect(uses(const Size(1032, 1376), TargetPlatform.android), isFalse);
    expect(uses(const Size(1032, 1376), TargetPlatform.iOS, web: true),
        isFalse);
  });

  test('resident sizing preserves phone and Android sizing, caps iPad scale', () {
    const tablet = Size(1032, 1376);
    expect(
      residentDesignSizeFor(const Size(390, 844),
          platform: TargetPlatform.iOS, isWeb: false),
      residentPhoneDesignSize,
    );
    expect(
      residentDesignSizeFor(tablet,
          platform: TargetPlatform.android, isWeb: false),
      residentPhoneDesignSize,
    );
    expect(
      residentDesignSizeFor(tablet,
          platform: TargetPlatform.iOS, isWeb: true),
      residentPhoneDesignSize,
    );
    final design = residentDesignSizeFor(tablet,
        platform: TargetPlatform.iOS, isWeb: false);
    expect(tablet.width / design.width, closeTo(1.25, 0.001));
    expect(tablet.height / design.height, closeTo(1.25, 0.001));
  });

  for (final size in [
    const Size(1032, 1376),
    const Size(1376, 1032),
    const Size(744, 1133),
  ]) {
    testWidgets('iPad sidebar retains navigation at $size', (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = size * 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var page = ResidentIpadPage.home;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ResidentIpadShell(
              destinations: const [
                ResidentIpadDestination(
                    ResidentIpadPage.home, Icons.home_outlined, 'Home'),
                ResidentIpadDestination(
                    ResidentIpadPage.payments, Icons.credit_card, 'Payments'),
              ],
              selectedPage: page,
              onSelected: (value) => setState(() => page = value),
              child: Builder(
                builder: (context) => Column(
                  children: [
                    Text('Content: ${page.name}'),
                    Text('Pane: ${MediaQuery.sizeOf(context).width}'),
                  ],
                ),
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      final shell = find.byKey(const ValueKey('resident-ipad-shell'));
      final payments =
          find.byKey(const ValueKey('resident-ipad-nav-payments'));
      final paneWidth = size.width - (size.width < 900 ? 76 : 222);
      expect(shell, findsOneWidget);
      expect(find.text('Content: home'), findsOneWidget);
      expect(find.text('Pane: $paneWidth'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(payments);
      await tester.pumpAndSettle();
      expect(shell, findsOneWidget);
      expect(find.text('Content: payments'), findsOneWidget);
      expect(find.text('Pane: $paneWidth'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

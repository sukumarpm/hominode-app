import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/src/widgets/resident_home_banner_content.dart';
import 'package:resident_app/src/widgets/resident_home_sizing.dart';

void main() {
  for (final size in [
    const Size(390, 844),
    const Size(1032, 1376),
    const Size(1376, 1032),
  ]) {
    for (final textScale in [1.0, 1.6]) {
      testWidgets('resident banner fits $size at text scale $textScale', (
        tester,
      ) async {
        tester.view.physicalSize = size * 2;
        tester.view.devicePixelRatio = 2;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(390, 844),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (_, _) => MaterialApp(
              home: Scaffold(
                body: MediaQuery(
                  data: MediaQueryData(
                    size: size,
                    textScaler: TextScaler.linear(textScale),
                  ),
                  child: Builder(
                    builder: (context) => Padding(
                      padding: EdgeInsets.symmetric(horizontal: 18.homeW),
                      child: SizedBox(
                        height: ResidentHomeBannerContent.heightFor(context),
                        width: double.infinity,
                        child: const ResidentHomeBannerContent(
                          eyebrow: 'YOUR COMMUNITY',
                          headline: 'A Better\nTomorrow',
                          subtitle: 'Modern living. Stronger community.',
                          index: 2,
                          count: 4,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Modern living. Stronger community.'), findsOneWidget);
        if (size.shortestSide >= 600) {
          expect(48.homeW, lessThanOrEqualTo(60));
          expect(29.homeSp, lessThanOrEqualTo(36.25));
        } else {
          expect(48.homeW, closeTo(48, 0.001));
        }
      });
    }
  }
}

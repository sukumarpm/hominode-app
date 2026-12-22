import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resident_app/src/widgets/resident_more_menu.dart';

const _labels = [
  'Visitors',
  'Announcements',
  'Events',
  'Messages',
  'Complaints',
  'Security',
  'Marketplace',
  'Profile',
  'Notifications',
];

void main() {
  for (final size in [
    const Size(390, 844),
    const Size(1032, 1376),
    const Size(1376, 1032),
  ]) {
    testWidgets('More sheet fits $size and all entries are reachable', (
      tester,
    ) async {
      tester.view.physicalSize = size * 2;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      String? selected;
      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(390, 844),
          minTextAdapt: true,
          splitScreenMode: true,
          builder: (_, _) => MaterialApp(
            theme: ThemeData(useMaterial3: true),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    backgroundColor: Colors.transparent,
                    builder: (sheetContext) => ResidentMoreMenu(
                      title: 'More',
                      actions: [
                        for (final label in _labels)
                          ResidentMoreMenuAction(
                            icon: Icons.apps,
                            label: label,
                            onTap: () {
                              selected = label;
                              Navigator.pop(sheetContext);
                            },
                          ),
                      ],
                    ),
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
      expect(tester.takeException(), isNull);
      final tiles = find.byType(ResidentMoreMenuAction);
      expect(tiles, findsNWidgets(9));
      expect(tester.getTopLeft(tiles.at(0)).dy, tester.getTopLeft(tiles.at(2)).dy);
      expect(tester.getTopLeft(tiles.at(3)).dy,
          greaterThan(tester.getTopLeft(tiles.at(0)).dy));
      await tester.ensureVisible(find.text('Notifications'));
      await tester.tap(find.text('Notifications'));
      await tester.pumpAndSettle();
      expect(selected, 'Notifications');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('short sheet scrolls to its final action with enlarged text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(780, 640);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ScreenUtilInit(
        designSize: const Size(390, 844),
        builder: (_, _) => MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: MediaQueryData(
                size: Size(390, 320),
                textScaler: TextScaler.linear(2.0),
              ),
              child: SizedBox(
                height: 180,
                child: ResidentMoreMenu(
                  title: 'More',
                  actions: [
                    for (final label in _labels)
                      ResidentMoreMenuAction(
                        label: label,
                        icon: Icons.apps,
                        onTap: () {},
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    await tester.ensureVisible(find.text('Notifications'));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, greaterThan(0));
    expect(tester.takeException(), isNull);
  });
}

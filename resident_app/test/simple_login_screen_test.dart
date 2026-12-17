import 'package:admin_app/theme/hominode_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:resident_app/src/screens/simple_login_screen.dart';
import 'package:resident_app/src/services/firebase_auth_service.dart';
import 'package:resident_app/src/services/single_app_role.dart';

class _FakePhoneAuthGateway implements ResidentPhoneAuthGateway {
  int sendCount = 0;
  String? lastPhoneNumber;

  @override
  String formatPhoneNumber(String phone) => phone;

  @override
  bool validatePhoneNumber(String phone) => true;

  @override
  Future<void> sendOtp({
    required String phoneNumber,
    required void Function(String verificationId) onCodeSent,
    required void Function(AuthResult result) onError,
    bool forceResend = false,
  }) async {
    sendCount++;
    lastPhoneNumber = phoneNumber;
    onCodeSent('verification-id');
  }
}

Widget _app(_FakePhoneAuthGateway gateway, {StaffOtpVerifier? staffOtpVerifier}) => ScreenUtilInit(
  designSize: const Size(390, 844),
  builder: (_, __) => MaterialApp(
    home: SimpleLoginScreen(
      authGateway: gateway,
      staffOtpVerifier: staffOtpVerifier,
      otpScreenBuilder: (_, __, intent) => Scaffold(body: Text('OTP started: $intent')),
    ),
  ),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets('common login offers three roles using one phone field', (tester) async {
    final gateway = _FakePhoneAuthGateway();
    await tester.pumpWidget(_app(gateway, staffOtpVerifier: (_, __, ___) async => null));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
        HominodeTheme.navy);
    expect(find.text('Select your role'), findsOneWidget);
    for (final role in SingleAppRole.values) {
      expect(find.byKey(ValueKey('role-${role.name}')), findsOneWidget);
    }
    final admin = find.byKey(const ValueKey('role-admin'));
    await tester.ensureVisible(admin);
    await tester.tap(admin);
    await tester.pumpAndSettle();
    expect(tester.widget<Semantics>(
      find.byKey(const ValueKey('role-selection-admin')),
    ).properties.selected, isTrue);
    expect(find.text('Request account deletion'), findsNothing);
    final security = find.byKey(const ValueKey('role-security'));
    await tester.ensureVisible(security);
    await tester.tap(security);
    await tester.pumpAndSettle();
    expect(tester.widget<Semantics>(
      find.byKey(const ValueKey('role-selection-security')),
    ).properties.selected, isTrue);
    expect(find.byType(TextField), findsOneWidget);
    expect(gateway.sendCount, 0);
  });


  testWidgets('Register link is not shown in active resident login', (
    tester,
  ) async {
    final gateway = _FakePhoneAuthGateway();
    await tester.pumpWidget(_app(gateway));

    expect(find.byKey(const Key('resident-register-link')), findsNothing);
    expect(find.text('New resident? Register'), findsNothing);
  });

  // The country prefix must not be stripped from a national number that
  // happens to begin with the same digits.
  for (final role in SingleAppRole.values) {
    testWidgets('${role.label} preserves Indian numbers beginning with 91', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'resident_login_country_iso2': 'IN',
      });
      final gateway = _FakePhoneAuthGateway();
      await tester.pumpWidget(
        _app(gateway, staffOtpVerifier: (_, __, ___) async => null),
      );
      await tester.pumpAndSettle();

      final roleButton = find.byKey(ValueKey('role-${role.name}'));
      await tester.ensureVisible(roleButton);
      await tester.tap(roleButton);
      await tester.pumpAndSettle();
      expect(find.text('+91'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '9100000001');
      await tester.ensureVisible(find.text('Send OTP'));
      await tester.tap(find.text('Send OTP'));
      await tester.pumpAndSettle();

      expect(gateway.sendCount, 1);
      expect(gateway.lastPhoneNumber, '+919100000001');
      expect(find.textContaining('OTP started:'), findsOneWidget);
      await tester.pump(const Duration(seconds: 65));
    });
  }

  testWidgets('Send OTP animates to OTP and returns to the same phone number', (tester) async {
    final gateway = _FakePhoneAuthGateway();
    await tester.pumpWidget(_app(gateway));

    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '+639171234567');
    await tester.ensureVisible(find.text('Send OTP'));
    await tester.tap(find.text('Send OTP'));
    await tester.pump();
    // The first route frame is offstage for Flutter's Hero measurements.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));

    final otpPage = find.textContaining('OTP started:');
    expect(otpPage, findsOneWidget);
    final route = ModalRoute.of(tester.element(otpPage))!;
    expect(route.offstage, isFalse);
    expect(route.transitionDuration, const Duration(milliseconds: 320));
    expect(route.reverseTransitionDuration, const Duration(milliseconds: 240));
    expect(route.animation!.value, greaterThan(0));
    expect(route.animation!.value, lessThan(1));
    await tester.pumpAndSettle();

    expect(gateway.sendCount, 1);
    expect(gateway.lastPhoneNumber, '+639171234567');
    expect(otpPage, findsOneWidget);

    Navigator.of(tester.element(otpPage)).pop();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '+639171234567');
    expect(find.text('Send OTP'), findsOneWidget);
    await tester.pump(const Duration(seconds: 65));
  });

  testWidgets('deletion entry sends the deletion intent through OTP route', (tester) async {
    final gateway = _FakePhoneAuthGateway();
    await tester.pumpWidget(_app(gateway));
    await tester.enterText(find.byType(TextField), '+639171234567');
    await tester.ensureVisible(find.text('Request account deletion'));
    await tester.tap(find.text('Request account deletion'));
    await tester.pumpAndSettle();
    expect(gateway.sendCount, 1);
    expect(find.textContaining('accountDeletion'), findsOneWidget);
    await tester.pump(const Duration(seconds: 65));
  });
}

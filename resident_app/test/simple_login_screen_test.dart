import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:resident_app/src/screens/simple_login_screen.dart';
import 'package:resident_app/src/services/firebase_auth_service.dart';
import 'package:resident_app/src/services/single_app_role.dart';

class _FakePhoneAuthGateway implements ResidentPhoneAuthGateway {
  int sendCount = 0;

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

  testWidgets('Send OTP starts resident OTP screen', (tester) async {
    final gateway = _FakePhoneAuthGateway();
    await tester.pumpWidget(_app(gateway));

    await tester.enterText(find.byType(TextField), '+639171234567');
    await tester.ensureVisible(find.text('Send OTP'));
    await tester.tap(find.text('Send OTP'));
    await tester.pumpAndSettle();

    expect(gateway.sendCount, 1);
    expect(find.textContaining('OTP started:'), findsOneWidget);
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

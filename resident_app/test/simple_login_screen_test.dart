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
    for (final role in SingleAppRole.values) {
      expect(find.widgetWithText(ChoiceChip, role.label), findsOneWidget);
    }
    await tester.tap(find.widgetWithText(ChoiceChip, 'Admin'));
    await tester.pumpAndSettle();
    expect(find.text('Admin Access'), findsOneWidget);
    expect(find.text('Request account deletion'), findsNothing);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Security'));
    await tester.pumpAndSettle();
    expect(find.text('Security Access'), findsOneWidget);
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

import 'package:admin_app/theme/hominode_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/country_dial_codes.dart';
import '../services/firebase_auth_service.dart';
import '../services/resident_auth_routing.dart';
import '../services/single_app_role.dart';
import 'verify_otp_screen_single_field.dart';

typedef ResidentOtpScreenBuilder =
    Widget Function(String phoneNumber, String verificationId, ResidentAuthenticationIntent intent);

class SimpleLoginScreen extends StatefulWidget {
  const SimpleLoginScreen({super.key, this.authGateway, this.otpScreenBuilder, this.staffOtpVerifier});

  final ResidentPhoneAuthGateway? authGateway;
  final ResidentOtpScreenBuilder? otpScreenBuilder;
  final StaffOtpVerifier? staffOtpVerifier;

  @override
  State<SimpleLoginScreen> createState() => _SimpleLoginScreenState();
}

class _SimpleLoginScreenState extends State<SimpleLoginScreen>
    with SingleTickerProviderStateMixin {
  static const String _countryPreferenceWriteKey =
      'resident_login_country_iso2';
  static const List<String> _countryPreferenceReadKeys = [
    _countryPreferenceWriteKey,
    'phone_country_iso2',
    'selected_country_iso2',
    'phone_country_code',
    'selected_country_code',
  ];

  static const CountryDialCode _defaultCountry = CountryDialCode(
    isoCode: 'PH',
    name: 'Philippines',
    dialCode: '+63',
  );

  final _phoneController = TextEditingController();
  final _phoneFocusNode = FocusNode();
  late final ResidentPhoneAuthGateway _authService;
  late final AnimationController _introController;
  late final Animation<double> _fadeAnimation;
  late final Animation<double> _logoScaleAnimation;
  late final Animation<Offset> _cardSlideAnimation;

  SingleAppRole _role = SingleAppRole.resident;
  bool _isLoading = false;
  bool _navigationStarted = false;
  String? _lastOtpPhone;
  String? _inlineError;
  CountryDialCode _selectedCountry = _defaultCountry;

  @override
  void initState() {
    super.initState();
    _authService = widget.authGateway ?? FirebaseAuthService();
    _introController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    final curve = CurvedAnimation(
      parent: _introController,
      curve: Curves.easeOutCubic,
    );
    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(curve);
    _logoScaleAnimation = Tween<double>(begin: 0.92, end: 1.0).animate(curve);
    _cardSlideAnimation = Tween<Offset>(
      begin: const Offset(0.0, 0.08),
      end: Offset.zero,
    ).animate(curve);
    _introController.forward();
    _initializeCountrySelection();
  }

  Future<void> _initializeCountrySelection() async {
    final prefs = await SharedPreferences.getInstance();
    String? savedIsoCode;
    for (final key in _countryPreferenceReadKeys) {
      final value = prefs.getString(key)?.trim();
      if (value != null && value.isNotEmpty) {
        savedIsoCode = value.toUpperCase();
        break;
      }
    }

    final localeIsoCode =
        WidgetsBinding.instance.platformDispatcher.locale.countryCode;

    final selected =
        _countryByIso(savedIsoCode) ??
        _countryByIso(localeIsoCode) ??
        _countryByIso('PH') ??
        _defaultCountry;

    if (!mounted) return;
    setState(() => _selectedCountry = selected);
  }

  CountryDialCode? _countryByIso(String? isoCode) {
    if (isoCode == null || isoCode.trim().isEmpty) return null;
    final upper = isoCode.toUpperCase();
    for (final country in kCountryDialCodes) {
      if (country.isoCode == upper) {
        return country;
      }
    }
    return null;
  }

  Future<void> _saveCountryIsoCode(String isoCode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_countryPreferenceWriteKey, isoCode.toUpperCase());
  }

  String _composeCanonicalPhone() {
    final raw = _phoneController.text.trim();
    if (raw.isEmpty) return '';

    if (raw.startsWith('+')) {
      final digits = raw.substring(1).replaceAll(RegExp(r'\D'), '');
      return digits.isEmpty ? '' : '+$digits';
    }

    // The country selector already supplies the dial code. Preserve national
    // numbers that start with the same digits (for example, +91 and 91...).
    // A complete international number must include its leading '+'.
    var localDigits = raw.replaceAll(RegExp(r'\D'), '');
    localDigits = localDigits.replaceFirst(RegExp(r'^0+'), '');

    return '${_selectedCountry.dialCode}$localDigits';
  }

  Future<void> _sendOtp({ResidentAuthenticationIntent intent = ResidentAuthenticationIntent.login}) async {
    if (_isLoading) return;

    FocusScope.of(context).unfocus();
    setState(() => _inlineError = null);

    final phone = _composeCanonicalPhone();

    if (!RegExp(r'^\+[1-9]\d{7,14}$').hasMatch(phone)) {
      _showInlineError('Enter a valid phone number.');
      return;
    }

    final selectedRole = _role;
    final forceResend = _lastOtpPhone == phone;

    setState(() {
      _isLoading = true;
      _navigationStarted = false;
    });

    var callbackFinished = false;

    // Safety fallback: Firebase should never leave the UI loading forever.
    Future.delayed(const Duration(seconds: 65), () {
      if (!mounted || callbackFinished || _navigationStarted || !_isLoading) {
        return;
      }

      callbackFinished = true;

      setState(() {
        _isLoading = false;
        _navigationStarted = false;
      });

      _showInlineError('OTP request timed out. Please try again.');
    });

    try {
      await _authService.sendOtp(
        phoneNumber: phone,

        // If this number already received an OTP in this login session,
        // use Firebase's Android resend token for the next request.
        forceResend: forceResend,

        onCodeSent: (verificationId) {
          if (!mounted || callbackFinished || _navigationStarted) return;

          callbackFinished = true;
          _navigationStarted = true;
          _lastOtpPhone = phone;

          setState(() {
            _inlineError = null;
          });

          final reduceMotion = MediaQuery.of(context).disableAnimations;
          Navigator.of(context)
              .push(
                PageRouteBuilder(
                  transitionDuration: reduceMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 320),
                  reverseTransitionDuration: reduceMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 240),
                  transitionsBuilder: (
                    context,
                    animation,
                    secondaryAnimation,
                    child,
                  ) {
                    if (reduceMotion) return child;
                    final eased = animation.drive(
                      CurveTween(curve: Curves.easeInOutCubic),
                    );
                    final offset = animation
                        .drive(CurveTween(curve: Curves.easeOutCubic))
                        .drive(
                          Tween<Offset>(
                            begin: const Offset(0, 0.025),
                            end: Offset.zero,
                          ),
                        );
                    return FadeTransition(
                      opacity: eased,
                      child: SlideTransition(position: offset, child: child),
                    );
                  },
                  pageBuilder: (_, __, ___) =>
                      widget.otpScreenBuilder?.call(phone, verificationId, intent) ??
                      VerifyOTPScreenSingleField(
                        mobileNumber: phone,
                        verificationId: verificationId,
                        intent: intent,
                        role: selectedRole,
                        staffOtpVerifier: widget.staffOtpVerifier,
                      ),
                ),
              )
              .then((_) {
                if (!mounted) return;

                setState(() {
                  _isLoading = false;
                  _navigationStarted = false;
                });
              });
        },

        onError: (result) {
          if (!mounted || callbackFinished) return;

          callbackFinished = true;

          setState(() {
            _isLoading = false;
            _navigationStarted = false;
          });

          _showInlineError(result.message ?? 'Unable to send OTP.');
        },
      );
    } catch (e, stackTrace) {
      callbackFinished = true;

      debugPrint('Resident OTP send failed (${e.runtimeType}).');
      debugPrintStack(stackTrace: stackTrace);

      if (!mounted) return;

      setState(() {
        _isLoading = false;
        _navigationStarted = false;
      });

      _showInlineError('Unable to send OTP. Please try again.');
    }
  }

  void _showInlineError(String message) {
    final value = message.trim();
    if (value.isEmpty) return;
    setState(() => _inlineError = value);
  }

  void _showContactAdmin() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF081F35),
        title: const Text(
          'Contact Admin',
          style: TextStyle(color: Colors.white),
        ),
        content: Text(
          _role == SingleAppRole.resident
              ? 'Your Resident account is created and managed by your Community Admin. Contact your Community Admin if you cannot access your account.'
              : 'Contact your administrator if you cannot access your ${_role.label} account.',
          style: TextStyle(color: Color(0xFFDDEBF2), height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _buildCountrySelector() {
    final disabled = _isLoading;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(14.r),
        onTap: disabled ? null : _openCountryPicker,
        child: Ink(
          padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 10.h),
          decoration: BoxDecoration(
            color: const Color(0xFF0A2A46),
            borderRadius: BorderRadius.circular(14.r),
            border: Border.all(
              color: disabled
                  ? HominodeTheme.blue
                  : const Color(0xFF245F84),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_selectedCountry.flag, style: TextStyle(fontSize: 16.sp)),
              SizedBox(width: 6.w),
              Text(
                _selectedCountry.dialCode,
                style: TextStyle(
                  color: disabled ? const Color(0xFFB8CEDB) : Colors.white,
                  fontSize: 14.sp.clamp(13.0, 15.0),
                  fontWeight: FontWeight.w600,
                ),
              ),
              SizedBox(width: 4.w),
              Icon(
                Icons.keyboard_arrow_down_rounded,
                color: disabled
                    ? const Color(0xFF7F9DB1)
                    : const Color(0xFF9CCFE0),
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openCountryPicker() async {
    final insets = MediaQuery.of(context).viewInsets;
    final selection = await showModalBottomSheet<CountryDialCode>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final searchController = TextEditingController();
        var filteredCountries = List<CountryDialCode>.from(kCountryDialCodes);

        return StatefulBuilder(
          builder: (context, setSheetState) {
            void applySearch(String query) {
              final normalized = query.trim().toLowerCase();
              setSheetState(() {
                if (normalized.isEmpty) {
                  filteredCountries = List<CountryDialCode>.from(
                    kCountryDialCodes,
                  );
                } else {
                  filteredCountries = kCountryDialCodes
                      .where((country) => country.matches(normalized))
                      .toList(growable: false);
                }
              });
            }

            return SafeArea(
              top: false,
              child: Padding(
                padding: EdgeInsets.only(bottom: insets.bottom),
                child: Container(
                  height: MediaQuery.of(context).size.height * 0.82,
                  decoration: BoxDecoration(
                    color: const Color(0xFF081F35),
                    borderRadius: BorderRadius.only(
                      topLeft: Radius.circular(24.r),
                      topRight: Radius.circular(24.r),
                    ),
                    border: Border.all(color: const Color(0xFF245F84)),
                  ),
                  child: Column(
                    children: [
                      SizedBox(height: 10.h),
                      Container(
                        width: 44.w,
                        height: 4.h,
                        decoration: BoxDecoration(
                          color: const Color(0xFF245F84),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                      SizedBox(height: 12.h),
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: 16.w),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Select country code',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 17.sp,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            IconButton(
                              onPressed: () => Navigator.of(sheetContext).pop(),
                              icon: const Icon(
                                Icons.close,
                                color: Color(0xFFA8DCEB),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: EdgeInsets.fromLTRB(16.w, 0, 16.w, 10.h),
                        child: TextField(
                          controller: searchController,
                          style: const TextStyle(color: Colors.white),
                          onChanged: applySearch,
                          decoration: InputDecoration(
                            hintText: 'Search country or code',
                            hintStyle: const TextStyle(
                              color: Color(0xFF7F9DB1),
                            ),
                            prefixIcon: const Icon(
                              Icons.search,
                              color: HominodeTheme.teal,
                            ),
                            suffixIcon: searchController.text.isEmpty
                                ? null
                                : IconButton(
                                    onPressed: () {
                                      searchController.clear();
                                      applySearch('');
                                    },
                                    icon: const Icon(
                                      Icons.clear,
                                      color: Color(0xFFB8CEDB),
                                    ),
                                  ),
                            filled: true,
                            fillColor: const Color(0xFF0A2A46),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14.r),
                              borderSide: const BorderSide(
                                color: Color(0xFF245F84),
                              ),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14.r),
                              borderSide: const BorderSide(
                                color: Color(0xFF245F84),
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14.r),
                              borderSide: const BorderSide(
                                color: HominodeTheme.teal,
                                width: 1.4,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: filteredCountries.isEmpty
                            ? Center(
                                child: Text(
                                  'No countries found',
                                  style: TextStyle(
                                    color: const Color(0xFFB8CEDB),
                                    fontSize: 14.sp,
                                  ),
                                ),
                              )
                            : ListView.separated(
                                keyboardDismissBehavior:
                                    ScrollViewKeyboardDismissBehavior.onDrag,
                                itemCount: filteredCountries.length,
                                separatorBuilder: (_, __) => Divider(
                                  height: 1,
                                  color: const Color(
                                    0xFF245F84,
                                  ).withValues(alpha: 0.7),
                                  indent: 16.w,
                                  endIndent: 16.w,
                                ),
                                itemBuilder: (context, index) {
                                  final country = filteredCountries[index];
                                  final isSelected =
                                      country.isoCode ==
                                      _selectedCountry.isoCode;
                                  return ListTile(
                                    dense: true,
                                    contentPadding: EdgeInsets.symmetric(
                                      horizontal: 16.w,
                                      vertical: 1.h,
                                    ),
                                    title: Row(
                                      children: [
                                        Text(
                                          country.flag,
                                          style: TextStyle(fontSize: 20.sp),
                                        ),
                                        SizedBox(width: 10.w),
                                        Expanded(
                                          child: Text(
                                            country.name,
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 15.sp,
                                              fontWeight: isSelected
                                                  ? FontWeight.w700
                                                  : FontWeight.w500,
                                            ),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        SizedBox(width: 8.w),
                                        Text(
                                          country.dialCode,
                                          style: TextStyle(
                                            color: const Color(0xFF9CCFE0),
                                            fontSize: 14.sp,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                    subtitle: Text(
                                      country.isoCode,
                                      style: TextStyle(
                                        color: const Color(0xFFB8CEDB),
                                        fontSize: 12.sp,
                                      ),
                                    ),
                                    trailing: isSelected
                                        ? const Icon(
                                            Icons.check_circle,
                                            color: HominodeTheme.teal,
                                          )
                                        : null,
                                    onTap: () =>
                                        Navigator.of(sheetContext).pop(country),
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );

    if (selection == null || !mounted) return;
    setState(() => _selectedCountry = selection);
    await _saveCountryIsoCode(selection.isoCode);
  }

  Widget _buildPrimaryButton({
    required String label,
    required VoidCallback? onTap,
  }) {
    final enabled = onTap != null;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(18.r),
        onTap: onTap,
        child: Ink(
          height: 50.h.clamp(46.0, 54.0),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18.r),
            gradient: enabled
                ? const LinearGradient(
                    colors: [HominodeTheme.teal, HominodeTheme.blue],
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                  )
                : const LinearGradient(
                    colors: [Color(0xFF486B80), Color(0xFF2C4A60)],
                  ),
            boxShadow: enabled
                ? [
                    BoxShadow(
                      color: HominodeTheme.teal.withValues(alpha: 0.35),
                      blurRadius: 20,
                      offset: const Offset(0, 8),
                    ),
                  ]
                : null,
          ),
          child: Center(
            child: _isLoading
                ? SizedBox(
                    width: 20.w,
                    height: 20.w,
                    child: const CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        label,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 15.sp.clamp(14.0, 16.0),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      SizedBox(width: 8.w),
                      Container(
                        width: 24.w.clamp(22.0, 28.0),
                        height: 24.w.clamp(22.0, 28.0),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.65),
                          ),
                        ),
                        child: Icon(
                          Icons.arrow_forward,
                          color: Colors.white,
                          size: 14.w,
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildInlineError() {
    final message = _inlineError;
    if (message == null || message.isEmpty) {
      return const SizedBox.shrink();
    }

    return Container(
      width: double.infinity,
      margin: EdgeInsets.only(top: 10.h),
      padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 10.h),
      decoration: BoxDecoration(
        color: const Color(0x66391020),
        borderRadius: BorderRadius.circular(12.r),
        border: Border.all(color: const Color(0xFFB9556F)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, color: Color(0xFFFF9AAF), size: 18),
          SizedBox(width: 8.w),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                color: const Color(0xFFFFDCE4),
                fontSize: 12.sp.clamp(12.0, 13.0),
                height: 1.35,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRoleSelector() {
    const roles = [SingleAppRole.admin, SingleAppRole.security, SingleAppRole.resident];
    const icons = {
      SingleAppRole.admin: Icons.admin_panel_settings_outlined,
      SingleAppRole.security: Icons.security_outlined,
      SingleAppRole.resident: Icons.groups_outlined,
    };
    return Column(
      children: [
        Text(
          'Select your role',
          style: TextStyle(
            color: Colors.white,
            fontSize: 19.sp.clamp(17.0, 20.0),
            fontWeight: FontWeight.w700,
          ),
        ),
        SizedBox(height: 12.h),
        Row(
          children: [
            for (final role in roles)
              Expanded(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 3.w),
                  child: Semantics(
                    key: ValueKey('role-selection-${role.name}'),
                    button: true,
                    selected: _role == role,
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        key: ValueKey('role-${role.name}'),
                        borderRadius: BorderRadius.circular(14.r),
                        onTap: _isLoading ? null : () {
                          setState(() {
                            _role = role;
                            _inlineError = null;
                          });
                        },
                        child: Ink(
                          height: 82.h.clamp(74.0, 90.0),
                          decoration: BoxDecoration(
                            color: _role == role
                                ? HominodeTheme.blue
                                : const Color(0xFF0A2A46),
                            borderRadius: BorderRadius.circular(14.r),
                            border: Border.all(
                              color: _role == role
                                  ? HominodeTheme.teal
                                  : const Color(0xFF245F84),
                              width: _role == role ? 2 : 1,
                            ),
                            boxShadow: _role == role ? [
                              BoxShadow(
                                color: HominodeTheme.teal.withValues(alpha: 0.20),
                                blurRadius: 10,
                              ),
                            ] : null,
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                icons[role],
                                size: 29.sp.clamp(24.0, 32.0),
                                color: _role == role
                                    ? HominodeTheme.teal
                                    : const Color(0xFFA8DCEB),
                              ),
                              SizedBox(height: 7.h),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  role.label,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 13.sp.clamp(12.0, 14.0),
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final insets = MediaQuery.of(context).viewInsets;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: HominodeTheme.navy,
        resizeToAvoidBottomInset: true,
        body: Stack(
          fit: StackFit.expand,
          children: [
            Image.asset(
              'assets/images/admin_login_background.png',
              package: 'admin_app',
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
            ),
            Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0xA8061C4C),
                    Color(0xD0082A46),
                    Color(0xF0061C4C),
                  ],
                ),
              ),
            ),
            SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final cardMaxWidth = constraints.maxWidth > 620
                      ? 520.0
                      : 600.0;

                  return SingleChildScrollView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: EdgeInsets.fromLTRB(
                      20.w,
                      12.h,
                      20.w,
                      (insets.bottom + 16.h).clamp(16.0, 220.0),
                    ),
                    child: FadeTransition(
                      opacity: _fadeAnimation,
                      child: Column(
                        children: [
                          ScaleTransition(
                            scale: _logoScaleAnimation,
                            child: Column(
                              children: [
                                SizedBox(height: 2.h),
                                Image.asset(
                                  'assets/branding/admin_transparent.png',
                                  package: 'admin_app',
                                  width: (constraints.maxWidth * 0.28).clamp(
                                    104.0,
                                    156.0,
                                  ),
                                  fit: BoxFit.contain,
                                ),
                                SizedBox(height: 4.h),
                                Text(
                                  'HOMINODE',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 24.sp.clamp(20.0, 24.0),
                                    letterSpacing: 1.8,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                SizedBox(height: 5.h),
                                Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 12.w),
                                  child: Text(
                                    'Smart housing society management, gate security, and digital community living—all in one place.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: const Color(0xFFA8DCEB),
                                      fontSize: 14.sp.clamp(13.0, 15.0),
                                      height: 1.4,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          SizedBox(height: 16.h),
                          SlideTransition(
                            position: _cardSlideAnimation,
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: cardMaxWidth,
                              ),
                              child: Container(
                                padding: EdgeInsets.all(16.w),
                                decoration: BoxDecoration(
                                  color: const Color(0xD3082340),
                                  borderRadius: BorderRadius.circular(24.r),
                                  border: Border.all(
                                    color: const Color(0xFF245F84),
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: HominodeTheme.teal.withValues(alpha: 0.25),
                                      blurRadius: 26,
                                      offset: const Offset(0, 14),
                                    ),
                                  ],
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (widget.staffOtpVerifier != null) ...[
                                      _buildRoleSelector(),
                                      SizedBox(height: 16.h),
                                      const Divider(color: Color(0xFF245F84)),
                                      SizedBox(height: 8.h),
                                    ],
                                    Text(
                                      'Phone number',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 17.sp.clamp(15.0, 17.0),
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    SizedBox(height: 5.h),
                                    Text(
                                      'Use the mobile number registered with your selected role.',
                                      style: TextStyle(
                                        color: const Color(0xFFB8CEDB),
                                        fontSize: 12.sp.clamp(12.0, 13.0),
                                        height: 1.35,
                                      ),
                                    ),
                                    SizedBox(height: 12.h),
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.center,
                                      children: [
                                        _buildCountrySelector(),
                                        SizedBox(width: 10.w),
                                        Expanded(
                                          child: TextField(
                                            controller: _phoneController,
                                            focusNode: _phoneFocusNode,
                                            onTapOutside: (_) => FocusScope.of(
                                              context,
                                            ).unfocus(),
                                            readOnly: _isLoading,
                                            keyboardType: TextInputType.phone,
                                            textInputAction:
                                                TextInputAction.done,
                                            onChanged: (_) {
                                              if (_inlineError != null) {
                                                setState(
                                                  () => _inlineError = null,
                                                );
                                              }
                                            },
                                            onSubmitted: (_) => _sendOtp(),
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 15.sp.clamp(14.0, 16.0),
                                              fontWeight: FontWeight.w500,
                                            ),
                                            decoration: InputDecoration(
                                              hintText: '912 345 6789',
                                              hintStyle: TextStyle(
                                                color: const Color(0xFF7F9DB1),
                                                fontSize: 14.sp,
                                              ),
                                              filled: true,
                                              fillColor: const Color(
                                                0xFF0A2A46,
                                              ),
                                              prefixIcon: const Icon(
                                                Icons.phone,
                                                color: HominodeTheme.teal,
                                              ),
                                              border: OutlineInputBorder(
                                                borderRadius:
                                                    BorderRadius.circular(14.r),
                                                borderSide: const BorderSide(
                                                  color: Color(0xFF245F84),
                                                ),
                                              ),
                                              enabledBorder: OutlineInputBorder(
                                                borderRadius:
                                                    BorderRadius.circular(14.r),
                                                borderSide: const BorderSide(
                                                  color: Color(0xFF245F84),
                                                ),
                                              ),
                                              focusedBorder: OutlineInputBorder(
                                                borderRadius:
                                                    BorderRadius.circular(14.r),
                                                borderSide: const BorderSide(
                                                  color: HominodeTheme.teal,
                                                  width: 1.4,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    SizedBox(height: 14.h),
                                    _buildPrimaryButton(
                                      label: 'Send OTP',
                                      onTap: _isLoading ? null : _sendOtp,
                                    ),
                                    SizedBox(height: 8.h),
                                    _buildInlineError(),
                                    SizedBox(height: 8.h),
                                    const Divider(color: Color(0xFF245F84)),
                                    SizedBox(height: 8.h),
                                    Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        const Icon(Icons.shield_outlined, color: HominodeTheme.teal, size: 22),
                                        SizedBox(width: 10.w),
                                        Expanded(
                                          child: Text(
                                            widget.staffOtpVerifier != null
                                                ? 'Access is restricted to authorized Hominode community Admins, Security staff and Residents only.'
                                                : 'Your Resident account must already be created by your Community Admin.',
                                            style: TextStyle(
                                              color: const Color(0xFFDDEBF2),
                                              height: 1.4,
                                              fontSize: 12.sp.clamp(11.0, 13.0),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          SizedBox(height: 6.h),
                          TextButton(
                            onPressed: _showContactAdmin,
                            child: Text(
                              'Need help? Contact Admin',
                              style: TextStyle(
                                color: const Color(0xFF9CCFE0),
                                fontSize: 12.sp.clamp(11.0, 13.0),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (_role == SingleAppRole.resident) TextButton(
                            onPressed: _isLoading
                                ? null
                                : () => _sendOtp(intent: ResidentAuthenticationIntent.accountDeletion),
                            child: Text(
                              'Request account deletion',
                              style: TextStyle(color: const Color(0xFF9CCFE0), fontSize: 12.sp.clamp(11.0, 13.0)),
                            ),
                          ),
                          SizedBox(height: 4.h),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _introController.dispose();
    _phoneController.dispose();
    _phoneFocusNode.dispose();
    super.dispose();
  }
}

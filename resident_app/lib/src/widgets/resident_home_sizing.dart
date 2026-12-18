import 'dart:math' as math;

import 'package:flutter_screenutil/flutter_screenutil.dart';

/// Keep phone sizing unchanged, and stop phone-design elements from growing
/// without bound on tablets. Accessibility text scaling still applies normally.
extension ResidentHomeSizing on num {
  double get homeW => _tabletCap(w);
  double get homeH => _tabletCap(h);
  double get homeR => _tabletCap(r);
  double get homeSp => _tabletCap(sp);

  double _tabletCap(double scaled) {
    final screen = ScreenUtil();
    final isTablet = math.min(screen.screenWidth, screen.screenHeight) >= 600;
    return isTablet ? math.min(scaled, toDouble() * 1.25) : scaled;
  }
}

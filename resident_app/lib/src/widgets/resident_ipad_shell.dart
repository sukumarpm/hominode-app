import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Only native iOS tablet-sized windows qualify. A narrow iPad multitasking
/// window falls back to the phone UI, as do all Android and web clients.
bool usesResidentIpadLayout(
  Size size, {
  TargetPlatform? platform,
  bool? isWeb,
}) =>
    !(isWeb ?? kIsWeb) &&
    (platform ?? defaultTargetPlatform) == TargetPlatform.iOS &&
    size.width.isFinite &&
    size.height.isFinite &&
    size.shortestSide >= 600;

const residentPhoneDesignSize = Size(390, 844);

/// ScreenUtil is initialized in the resident role only. Limit its phone-based
/// enlargement on iPad across all resident pages, including modal routes.
Size residentDesignSizeFor(
  Size size, {
  TargetPlatform? platform,
  bool? isWeb,
}) {
  if (!usesResidentIpadLayout(size, platform: platform, isWeb: isWeb)) {
    return residentPhoneDesignSize;
  }
  return Size(
    math.max(residentPhoneDesignSize.width, size.width / 1.25),
    math.max(residentPhoneDesignSize.height, size.height / 1.25),
  );
}

enum ResidentIpadPage {
  home,
  visitors,
  amenities,
  payments,
  community,
  events,
  messages,
  complaints,
  security,
  marketplace,
  profile,
  notifications,
}

class ResidentIpadDestination {
  const ResidentIpadDestination(this.page, this.icon, this.label);

  final ResidentIpadPage page;
  final IconData icon;
  final String label;
}

/// Native Flutter sidebar. The parent retains screen state and authorization.
class ResidentIpadShell extends StatelessWidget {
  const ResidentIpadShell({
    super.key,
    required this.destinations,
    required this.selectedPage,
    required this.onSelected,
    required this.child,
  });

  final List<ResidentIpadDestination> destinations;
  final ResidentIpadPage selectedPage;
  final ValueChanged<ResidentIpadPage> onSelected;
  final Widget child;

  static const _navy = Color(0xFF0B2141);
  static const _selected = Color(0xFF1765DF);

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: const Color(0xFFEDF3FA),
    child: SafeArea(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 900;
          return Row(
            key: const ValueKey('resident-ipad-shell'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: compact ? 76 : 222,
                child: Material(
                  color: _navy,
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 24,
                          horizontal: 10,
                        ),
                        child: compact
                            ? const Icon(Icons.home_work_outlined,
                                color: Colors.white, size: 30)
                            : const Text(
                                'HOMINODE',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 20,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 2,
                                ),
                              ),
                      ),
                      Expanded(
                        child: ListView(
                          padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                          children: [
                            for (final destination in destinations)
                              _destination(destination, compact),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, pane) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      size: Size(pane.maxWidth, pane.maxHeight),
                    ),
                    child: child,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );

  Widget _destination(ResidentIpadDestination destination, bool compact) {
    final selected = destination.page == selectedPage;
    final foreground = selected ? Colors.white : const Color(0xFFD3E5FF);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Semantics(
        selected: selected,
        button: true,
        label: destination.label,
        child: Tooltip(
          message: destination.label,
          child: Material(
            color: selected ? _selected : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              key: ValueKey('resident-ipad-nav-${destination.page.name}'),
              borderRadius: BorderRadius.circular(12),
              onTap: () => onSelected(destination.page),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                  child: Row(
                    mainAxisAlignment: compact
                        ? MainAxisAlignment.center
                        : MainAxisAlignment.start,
                    children: [
                      Icon(destination.icon, color: foreground, size: 22),
                      if (!compact) ...[
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            destination.label,
                            style: TextStyle(
                              color: foreground,
                              fontSize: 14,
                              fontWeight: selected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

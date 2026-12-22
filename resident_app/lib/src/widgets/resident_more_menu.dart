import 'dart:ui';

import 'package:flutter/material.dart';

import 'resident_home_sizing.dart';

/// The More sheet uses its own available width, not the full device width.
/// On iPad the modal route can be much narrower than the screen.
class ResidentMoreMenu extends StatelessWidget {
  const ResidentMoreMenu({
    super.key,
    required this.title,
    required this.actions,
  });

  final String title;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: ClipRRect(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28.homeR)),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          padding: EdgeInsets.fromLTRB(
            20.homeW,
            12.homeH,
            20.homeW,
            24.homeH,
          ),
          color: Colors.white.withValues(alpha: .94),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 38.homeW,
                  height: 4.homeH,
                  decoration: BoxDecoration(
                    color: const Color(0xFFCBD5E1),
                    borderRadius: BorderRadius.circular(4.homeR),
                  ),
                ),
                SizedBox(height: 16.homeH),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 20.homeSp,
                      fontWeight: FontWeight.w800,
                      color: const Color(0xFF0E2247),
                    ),
                  ),
                ),
                SizedBox(height: 12.homeH),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final spacing = 10.homeW;
                    // A tiny rounding margin keeps the third tile on its row.
                    final tileWidth =
                        (constraints.maxWidth - 2 * spacing) / 3 - 0.01;
                    return Wrap(
                      spacing: spacing,
                      runSpacing: 10.homeH,
                      children: [
                        for (final action in actions)
                          SizedBox(width: tileWidth, child: action),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class ResidentMoreMenuAction extends StatelessWidget {
  const ResidentMoreMenuAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(16.homeR),
    child: Padding(
      padding: EdgeInsets.symmetric(
        vertical: 12.homeH,
        horizontal: 4.homeW,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 48.homeW,
            height: 48.homeW,
            decoration: BoxDecoration(
              color: const Color(0xFFEAF1F7),
              borderRadius: BorderRadius.circular(16.homeR),
            ),
            child: Icon(
              icon,
              color: const Color(0xFF173B60),
              size: 23.homeW,
            ),
          ),
          SizedBox(height: 6.homeH),
          Text(
            label,
            softWrap: true,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: const Color(0xFF23364D),
              fontSize: 11.homeSp,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    ),
  );
}

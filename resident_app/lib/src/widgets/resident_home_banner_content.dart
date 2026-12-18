import 'package:flutter/material.dart';

import 'resident_home_sizing.dart';

/// The text and indicators layered over the community image.
class ResidentHomeBannerContent extends StatelessWidget {
  const ResidentHomeBannerContent({
    required this.eyebrow,
    required this.headline,
    required this.subtitle,
    required this.index,
    required this.count,
    super.key,
  });

  final String eyebrow;
  final String headline;
  final String subtitle;
  final int index;
  final int count;

  static const _navy = Color(0xFF082F73);
  static const _ink = Color(0xFF0E2247);

  /// Match the bounded vertical and horizontal scaling of the banner content.
  static double heightFor(BuildContext context) =>
      204.homeH * MediaQuery.textScalerOf(context).scale(1);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.all(20.homeW),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            eyebrow,
            style: TextStyle(
              color: _navy,
              fontSize: 10.homeSp,
              letterSpacing: 3,
              fontWeight: FontWeight.w800,
            ),
          ),
          SizedBox(height: 7.homeH),
          Text(
            headline,
            style: TextStyle(
              color: _ink,
              fontSize: 29.homeSp,
              height: 1.02,
              fontWeight: FontWeight.w800,
            ),
          ),
          SizedBox(height: 8.homeH),
          Text(
            subtitle,
            maxLines: 2,
            style: TextStyle(
              color: const Color(0xFF40536B),
              fontSize: 12.5.homeSp,
            ),
          ),
          const Spacer(),
          if (count > 1)
            Row(
              children: List.generate(
                count,
                (i) => Container(
                  margin: EdgeInsets.only(right: 6.homeW),
                  width: i == index ? 16.homeW : 7.homeW,
                  height: 7.homeW,
                  decoration: BoxDecoration(
                    color: i == index
                        ? _navy
                        : _navy.withValues(alpha: .3),
                    borderRadius: BorderRadius.circular(8.homeR),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

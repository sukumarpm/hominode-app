import 'package:flutter/material.dart';

enum ParkingIllustrationType { car, twoWheeler, empty }

class ParkingSlotIllustration extends StatelessWidget {
  const ParkingSlotIllustration({required this.type, super.key});

  final ParkingIllustrationType type;

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 1.8,
    child: Semantics(
      label: switch (type) {
        ParkingIllustrationType.car => 'Premium silver car',
        ParkingIllustrationType.twoWheeler => 'Premium blue two wheeler',
        ParkingIllustrationType.empty => 'Empty parking bay',
      },
      child: CustomPaint(
        painter: _VehiclePainter(
          type != ParkingIllustrationType.empty,
          type == ParkingIllustrationType.twoWheeler,
        ),
      ),
    ),
  );
}

// Approved vector paths reused from security_app/lib/parking/parking_artwork.dart.
// Only the fitting transform differs; the public widget and its dimensions stay intact.
class _VehiclePainter extends CustomPainter {
  _VehiclePainter(this.vehicle, this.twoWheeler);
  final bool vehicle, twoWheeler;
  @override
  void paint(Canvas canvas, Size size) {
    // Fit the portrait artwork into the existing landscape card without stretching.
    final scale = size.width / 100 < size.height / 134
        ? size.width / 100
        : size.height / 134;
    final bounds = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(8),
    );
    canvas.save();
    canvas.clipRRect(bounds);
    canvas.drawRRect(bounds, Paint()..color = const Color(0xffdce4ed));
    canvas.translate(
      (size.width - 100 * scale) / 2,
      (size.height - 134 * scale) / 2,
    );
    canvas.scale(scale);
    canvas.translate(-70, 0);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(70, 0, 100, 134),
        const Radius.circular(8),
      ),
      Paint()..color = const Color(0xffdce4ed),
    );
    for (final x in [80.0, 160.0]) {
      if (vehicle) {
        canvas.drawLine(
          Offset(x, 8),
          Offset(x, 126),
          Paint()
            ..color = Colors.white
            ..strokeWidth = 2,
        );
      } else {
        for (double y = 8; y < 126; y += 11) {
          canvas.drawLine(
            Offset(x, y),
            Offset(x, y + 6),
            Paint()
              ..color = Colors.white
              ..strokeWidth = 2,
          );
        }
      }
    }
    if (!vehicle) {
      final t = TextPainter(
        text: const TextSpan(
          text: 'P',
          style: TextStyle(
            color: Color(0xff899db1),
            fontSize: 30,
            fontWeight: FontWeight.w300,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      t.paint(canvas, Offset(120 - t.width / 2, 67 - t.height / 2));
      canvas.restore();
      return;
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(twoWheeler ? 109 : 94, 14, twoWheeler ? 22 : 52, 110),
        const Radius.circular(15),
      ),
      Paint()
        ..color = const Color(0x221c3046)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    );
    if (twoWheeler) {
      {
        final p = Path()
          ..moveTo(117.0, 19.0)
          ..quadraticBezierTo(120.0, 17.0, 123.0, 19.0)
          ..lineTo(124.0, 33.0)
          ..quadraticBezierTo(120.0, 36.0, 116.0, 33.0)
          ..close()
          ..moveTo(116.0, 104.0)
          ..quadraticBezierTo(120.0, 102.0, 124.0, 104.0)
          ..lineTo(124.0, 121.0)
          ..quadraticBezierTo(120.0, 124.0, 116.0, 121.0)
          ..close();
        canvas.drawPath(p, Paint()..color = Color(0xff1d2732));
      }
      {
        final p = Path()
          ..moveTo(119.0, 20.0)
          ..lineTo(119.0, 31.0)
          ..moveTo(119.0, 112.0)
          ..lineTo(119.0, 121.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff53606c)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .65
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(114.0, 36.0)
          ..lineTo(113.0, 52.0)
          ..moveTo(126.0, 36.0)
          ..lineTo(127.0, 52.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffa7b7c5)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.8
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(116.0, 29.0)
          ..quadraticBezierTo(120.0, 25.0, 124.0, 29.0)
          ..lineTo(125.0, 43.0)
          ..quadraticBezierTo(120.0, 46.0, 115.0, 43.0)
          ..close();
        canvas.drawPath(
          p,
          Paint()
            ..shader = LinearGradient(
              colors: [Color(0xff153e68), Color(0xff6799c1), Color(0xff245e91)],
            ).createShader(const Rect.fromLTWH(90, 10, 60, 115)),
        );
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff254e76)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .5
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(118.0, 29.0)
          ..quadraticBezierTo(117.0, 35.0, 118.0, 41.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffc0d7e8)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .8
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(111.0, 47.0)
          ..lineTo(106.0, 39.0)
          ..moveTo(129.0, 47.0)
          ..lineTo(134.0, 39.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff586977)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.1
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(106.0, 39.0)
          ..cubicTo(103.0, 40.0, 100.0, 38.0, 100.0, 36.0)
          ..cubicTo(100.0, 34.0, 105.0, 34.0, 107.0, 36.0)
          ..close()
          ..moveTo(134.0, 39.0)
          ..cubicTo(137.0, 40.0, 140.0, 38.0, 140.0, 36.0)
          ..cubicTo(140.0, 34.0, 135.0, 34.0, 133.0, 36.0)
          ..close();
        canvas.drawPath(p, Paint()..color = Color(0xff4a6073));
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff9bafbf)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .6
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(107.0, 45.0)
          ..lineTo(113.0, 48.0)
          ..lineTo(120.0, 46.0)
          ..lineTo(127.0, 48.0)
          ..lineTo(133.0, 45.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff718596)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.9
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(104.0, 44.0)
          ..lineTo(109.0, 46.0)
          ..moveTo(131.0, 46.0)
          ..lineTo(136.0, 44.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff202d39)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.4
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(113.0, 41.0)
          ..quadraticBezierTo(120.0, 35.0, 127.0, 41.0)
          ..lineTo(126.0, 48.0)
          ..quadraticBezierTo(120.0, 51.0, 114.0, 48.0)
          ..close();
        canvas.drawPath(
          p,
          Paint()
            ..shader = LinearGradient(
              colors: [Color(0xff172b3e), Color(0xff344e65), Color(0xff102337)],
            ).createShader(const Rect.fromLTWH(90, 10, 60, 115)),
        );
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff99b3c8)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .55
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(115.0, 41.0)
          ..quadraticBezierTo(120.0, 38.0, 125.0, 41.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffc7deed)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .7
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(116.0, 48.0)
          ..lineTo(124.0, 48.0)
          ..lineTo(123.0, 51.0)
          ..lineTo(117.0, 51.0)
          ..close();
        canvas.drawPath(p, Paint()..color = Color(0xffd6e6f0));
      }
      {
        final p = Path()
          ..moveTo(117.0, 47.0)
          ..lineTo(123.0, 47.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xfff4fbff)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .8
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(113.0, 53.0)
          ..quadraticBezierTo(120.0, 48.0, 127.0, 53.0)
          ..lineTo(131.0, 65.0)
          ..lineTo(128.0, 82.0)
          ..lineTo(112.0, 82.0)
          ..lineTo(109.0, 65.0)
          ..close();
        canvas.drawPath(p, Paint()..color = Color(0xff25394a));
      }
      {
        final p = Path()
          ..moveTo(114.0, 51.0)
          ..quadraticBezierTo(120.0, 48.0, 126.0, 51.0)
          ..cubicTo(128.0, 55.0, 131.0, 60.0, 130.0, 65.0)
          ..quadraticBezierTo(128.0, 72.0, 124.0, 76.0)
          ..lineTo(116.0, 76.0)
          ..quadraticBezierTo(112.0, 72.0, 110.0, 65.0)
          ..cubicTo(109.0, 60.0, 112.0, 55.0, 114.0, 51.0)
          ..close();
        canvas.drawPath(
          p,
          Paint()
            ..shader = LinearGradient(
              colors: [Color(0xff153e68), Color(0xff6799c1), Color(0xff245e91)],
            ).createShader(const Rect.fromLTWH(90, 10, 60, 115)),
        );
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff234d75)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .55
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(115.0, 53.0)
          ..quadraticBezierTo(111.0, 61.0, 113.0, 66.0)
          ..lineTo(117.0, 70.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffafcde2)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .85
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(126.0, 54.0)
          ..quadraticBezierTo(130.0, 62.0, 127.0, 67.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff153d64)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .8
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(118.0, 56.0)
          ..quadraticBezierTo(120.0, 54.0, 122.0, 56.0)
          ..lineTo(122.0, 59.0)
          ..quadraticBezierTo(120.0, 61.0, 118.0, 59.0)
          ..close();
        canvas.drawPath(p, Paint()..color = Color(0xff9aacbc));
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffe2ebf2)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .5
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(112.0, 75.0)
          ..lineTo(108.0, 87.0)
          ..moveTo(128.0, 75.0)
          ..lineTo(132.0, 87.0)
          ..moveTo(111.0, 83.0)
          ..lineTo(106.0, 84.0)
          ..moveTo(129.0, 83.0)
          ..lineTo(134.0, 84.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff768897)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(130.0, 85.0)
          ..quadraticBezierTo(134.0, 85.0, 134.0, 89.0)
          ..lineTo(132.0, 106.0)
          ..lineTo(129.0, 106.0)
          ..close();
        canvas.drawPath(p, Paint()..color = Color(0xff8c9ba8));
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffcbd4dc)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .7
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(132.0, 91.0)
          ..lineTo(131.0, 102.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff4e626f)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(113.0, 74.0)
          ..quadraticBezierTo(120.0, 71.0, 127.0, 74.0)
          ..lineTo(129.0, 95.0)
          ..lineTo(126.0, 108.0)
          ..quadraticBezierTo(120.0, 112.0, 114.0, 108.0)
          ..lineTo(111.0, 95.0)
          ..close();
        canvas.drawPath(
          p,
          Paint()
            ..shader = LinearGradient(
              colors: [Color(0xff153e68), Color(0xff6799c1), Color(0xff245e91)],
            ).createShader(const Rect.fromLTWH(90, 10, 60, 115)),
        );
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff244e75)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .6
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(115.0, 74.0)
          ..quadraticBezierTo(120.0, 72.0, 125.0, 74.0)
          ..lineTo(127.0, 90.0)
          ..quadraticBezierTo(120.0, 96.0, 113.0, 90.0)
          ..close();
        canvas.drawPath(
          p,
          Paint()
            ..shader = LinearGradient(
              colors: [Color(0xff18232e), Color(0xff36424d), Color(0xff141e29)],
            ).createShader(const Rect.fromLTWH(90, 10, 60, 115)),
        );
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff7f919f)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .45
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(114.0, 93.0)
          ..quadraticBezierTo(120.0, 96.0, 126.0, 93.0)
          ..lineTo(125.0, 103.0)
          ..quadraticBezierTo(120.0, 106.0, 115.0, 103.0)
          ..close();
        canvas.drawPath(
          p,
          Paint()
            ..shader = LinearGradient(
              colors: [Color(0xff18232e), Color(0xff36424d), Color(0xff141e29)],
            ).createShader(const Rect.fromLTWH(90, 10, 60, 115)),
        );
      }
      {
        final p = Path()
          ..moveTo(115.0, 77.0)
          ..lineTo(114.0, 88.0)
          ..moveTo(125.0, 77.0)
          ..lineTo(126.0, 88.0)
          ..moveTo(116.0, 97.0)
          ..lineTo(117.0, 101.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff6c7b87)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .45
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(113.0, 96.0)
          ..lineTo(112.0, 104.0)
          ..moveTo(127.0, 96.0)
          ..lineTo(128.0, 104.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffaec3d3)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .8
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(116.0, 108.0)
          ..quadraticBezierTo(120.0, 110.0, 124.0, 108.0)
          ..lineTo(123.0, 111.0)
          ..lineTo(117.0, 111.0)
          ..close();
        canvas.drawPath(p, Paint()..color = Color(0xffad3e4c));
      }
      {
        final p = Path()
          ..moveTo(117.0, 108.7)
          ..lineTo(123.0, 108.7);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xfff08d95)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .6
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(118.0, 113.0)
          ..lineTo(122.0, 113.0)
          ..lineTo(122.0, 116.0)
          ..lineTo(118.0, 116.0)
          ..close();
        canvas.drawPath(p, Paint()..color = Color(0xffd2dce4));
      }
    } else {
      {
        final p = Path()
          ..moveTo(94.0, 32.0)
          ..quadraticBezierTo(93.2, 32.0, 93.2, 34.0)
          ..lineTo(93.2, 45.0)
          ..lineTo(96.0, 45.0)
          ..lineTo(96.0, 32.0)
          ..close()
          ..moveTo(146.0, 32.0)
          ..quadraticBezierTo(146.8, 32.0, 146.8, 34.0)
          ..lineTo(146.8, 45.0)
          ..lineTo(144.0, 45.0)
          ..lineTo(144.0, 32.0)
          ..close()
          ..moveTo(95.0, 95.0)
          ..lineTo(94.2, 95.0)
          ..lineTo(94.2, 107.0)
          ..quadraticBezierTo(94.2, 109.0, 96.0, 109.0)
          ..lineTo(97.0, 109.0)
          ..lineTo(97.0, 95.0)
          ..close()
          ..moveTo(145.0, 95.0)
          ..lineTo(145.8, 95.0)
          ..lineTo(145.8, 107.0)
          ..quadraticBezierTo(145.8, 109.0, 144.0, 109.0)
          ..lineTo(143.0, 109.0)
          ..lineTo(143.0, 95.0)
          ..close();
        canvas.drawPath(p, Paint()..color = Color(0xff25303b));
      }
      {
        final p = Path()
          ..moveTo(109.0, 11.0)
          ..cubicTo(103.0, 11.0, 99.0, 15.0, 97.0, 23.0)
          ..cubicTo(94.0, 36.0, 94.0, 52.0, 94.0, 68.0)
          ..lineTo(95.0, 105.0)
          ..cubicTo(95.0, 116.0, 99.0, 121.0, 106.0, 123.0)
          ..quadraticBezierTo(120.0, 125.0, 134.0, 123.0)
          ..cubicTo(141.0, 121.0, 145.0, 116.0, 145.0, 105.0)
          ..lineTo(146.0, 68.0)
          ..cubicTo(146.0, 52.0, 146.0, 36.0, 143.0, 23.0)
          ..cubicTo(141.0, 15.0, 137.0, 11.0, 131.0, 11.0)
          ..close();
        canvas.drawPath(
          p,
          Paint()
            ..shader = LinearGradient(
              colors: [
                Color(0xff9aaab9),
                Colors.white,
                Color(0xffeef3f7),
                Color(0xff8294a5),
              ],
            ).createShader(const Rect.fromLTWH(90, 10, 60, 115)),
        );
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff8194a5)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .65
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(104.0, 15.0)
          ..quadraticBezierTo(120.0, 11.0, 136.0, 15.0)
          ..moveTo(100.0, 26.0)
          ..quadraticBezierTo(120.0, 20.0, 140.0, 26.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffb1beca)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .65
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(112.0, 13.5)
          ..quadraticBezierTo(120.0, 12.5, 128.0, 13.5);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff788b9c)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(99.0, 20.0)
          ..lineTo(109.0, 17.5)
          ..lineTo(108.0, 21.0)
          ..quadraticBezierTo(103.0, 24.0, 98.5, 25.0)
          ..close()
          ..moveTo(141.0, 20.0)
          ..lineTo(131.0, 17.5)
          ..lineTo(132.0, 21.0)
          ..quadraticBezierTo(137.0, 24.0, 141.5, 25.0)
          ..close();
        canvas.drawPath(p, Paint()..color = Color(0xffbfd0de));
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffa0b1c0)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .45
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(100.0, 21.0)
          ..lineTo(107.0, 19.5)
          ..moveTo(140.0, 21.0)
          ..lineTo(133.0, 19.5);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xfff8fdff)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.3
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(104.0, 27.0)
          ..lineTo(101.0, 38.0)
          ..moveTo(136.0, 27.0)
          ..lineTo(139.0, 38.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffaebdc9)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .6
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(106.0, 26.0)
          ..quadraticBezierTo(120.0, 23.0, 134.0, 26.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffffffff)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .9
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(103.0, 40.0)
          ..quadraticBezierTo(120.0, 34.0, 137.0, 40.0)
          ..lineTo(141.0, 54.0)
          ..quadraticBezierTo(120.0, 50.0, 99.0, 54.0)
          ..close();
        canvas.drawPath(
          p,
          Paint()
            ..shader = LinearGradient(
              colors: [Color(0xff172b3e), Color(0xff344e65), Color(0xff102337)],
            ).createShader(const Rect.fromLTWH(90, 10, 60, 115)),
        );
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff647e93)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .6
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(105.0, 40.0)
          ..quadraticBezierTo(120.0, 36.0, 135.0, 40.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffb7cfdf)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .75
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(104.0, 42.0)
          ..lineTo(108.0, 51.0)
          ..moveTo(108.0, 41.0)
          ..lineTo(112.0, 50.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffb2cddd)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.1
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(98.0, 49.0)
          ..lineTo(102.0, 56.0)
          ..lineTo(102.0, 73.0)
          ..lineTo(97.0, 73.0)
          ..close()
          ..moveTo(142.0, 49.0)
          ..lineTo(138.0, 56.0)
          ..lineTo(138.0, 73.0)
          ..lineTo(143.0, 73.0)
          ..close()
          ..moveTo(97.0, 76.0)
          ..lineTo(102.0, 76.0)
          ..lineTo(104.0, 92.0)
          ..lineTo(98.0, 101.0)
          ..close()
          ..moveTo(143.0, 76.0)
          ..lineTo(138.0, 76.0)
          ..lineTo(136.0, 92.0)
          ..lineTo(142.0, 101.0)
          ..close();
        canvas.drawPath(
          p,
          Paint()
            ..shader = LinearGradient(
              colors: [Color(0xff172b3e), Color(0xff344e65), Color(0xff102337)],
            ).createShader(const Rect.fromLTWH(90, 10, 60, 115)),
        );
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff7c93a6)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .45
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(98.0, 57.0)
          ..lineTo(98.0, 70.0)
          ..moveTo(142.0, 57.0)
          ..lineTo(142.0, 70.0)
          ..moveTo(98.5, 79.0)
          ..lineTo(99.0, 92.0)
          ..moveTo(141.5, 79.0)
          ..lineTo(141.0, 92.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffa5bdcf)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .55
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(104.0, 56.0)
          ..quadraticBezierTo(120.0, 52.0, 136.0, 56.0)
          ..lineTo(135.0, 89.0)
          ..quadraticBezierTo(120.0, 93.0, 105.0, 89.0)
          ..close();
        canvas.drawPath(
          p,
          Paint()
            ..shader = LinearGradient(
              colors: [Color(0xffdce4eb), Colors.white, Color(0xffc0cdd8)],
            ).createShader(const Rect.fromLTWH(90, 10, 60, 115)),
        );
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffbdcbd6)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .55
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(107.0, 59.0)
          ..quadraticBezierTo(120.0, 56.0, 133.0, 59.0)
          ..moveTo(107.0, 61.0)
          ..lineTo(108.0, 85.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffffffff)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .8
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(133.0, 61.0)
          ..lineTo(132.0, 85.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffb2c2ce)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .55
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(105.0, 93.0)
          ..quadraticBezierTo(120.0, 97.0, 135.0, 93.0)
          ..lineTo(140.0, 106.0)
          ..quadraticBezierTo(120.0, 111.0, 100.0, 106.0)
          ..close();
        canvas.drawPath(
          p,
          Paint()
            ..shader = LinearGradient(
              colors: [Color(0xff172b3e), Color(0xff344e65), Color(0xff102337)],
            ).createShader(const Rect.fromLTWH(90, 10, 60, 115)),
        );
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff6b8296)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .55
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(106.0, 96.0)
          ..quadraticBezierTo(120.0, 100.0, 134.0, 96.0)
          ..moveTo(104.0, 100.0)
          ..quadraticBezierTo(120.0, 104.0, 136.0, 100.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffa2b8c9)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .4
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(103.0, 112.0)
          ..quadraticBezierTo(120.0, 116.0, 137.0, 112.0)
          ..moveTo(102.0, 119.0)
          ..quadraticBezierTo(120.0, 123.0, 138.0, 119.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffa0b1c0)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .7
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(109.0, 116.0)
          ..quadraticBezierTo(120.0, 118.0, 131.0, 116.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffffffff)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .8
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(95.0, 49.0)
          ..lineTo(91.0, 49.0)
          ..quadraticBezierTo(88.0, 49.0, 88.0, 53.0)
          ..lineTo(94.0, 54.0)
          ..close()
          ..moveTo(145.0, 49.0)
          ..lineTo(149.0, 49.0)
          ..quadraticBezierTo(152.0, 49.0, 152.0, 53.0)
          ..lineTo(146.0, 54.0)
          ..close();
        canvas.drawPath(
          p,
          Paint()
            ..shader = LinearGradient(
              colors: [
                Color(0xff9aaab9),
                Colors.white,
                Color(0xffeef3f7),
                Color(0xff8294a5),
              ],
            ).createShader(const Rect.fromLTWH(90, 10, 60, 115)),
        );
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff8396a7)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .6
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(89.0, 52.0)
          ..lineTo(93.0, 52.0)
          ..moveTo(147.0, 52.0)
          ..lineTo(151.0, 52.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xfff5f9fc)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .7
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(96.0, 57.0)
          ..lineTo(97.0, 99.0)
          ..moveTo(144.0, 57.0)
          ..lineTo(143.0, 99.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffffffff)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .7
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(96.5, 74.0)
          ..lineTo(99.0, 74.0)
          ..moveTo(141.0, 74.0)
          ..lineTo(143.5, 74.0)
          ..moveTo(98.0, 94.0)
          ..lineTo(100.0, 93.0)
          ..moveTo(140.0, 93.0)
          ..lineTo(142.0, 94.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff8b9eae)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .8
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(98.0, 110.0)
          ..lineTo(105.0, 113.0)
          ..lineTo(104.0, 117.0)
          ..lineTo(98.0, 115.0)
          ..close()
          ..moveTo(142.0, 110.0)
          ..lineTo(135.0, 113.0)
          ..lineTo(136.0, 117.0)
          ..lineTo(142.0, 115.0)
          ..close();
        canvas.drawPath(p, Paint()..color = Color(0xffa53b4b));
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff8b3543)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .4
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(99.0, 112.0)
          ..lineTo(103.0, 114.0)
          ..moveTo(141.0, 112.0)
          ..lineTo(137.0, 114.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xffed8a91)
            ..style = PaintingStyle.stroke
            ..strokeWidth = .75
            ..strokeCap = StrokeCap.round,
        );
      }
      {
        final p = Path()
          ..moveTo(115.0, 120.0)
          ..lineTo(125.0, 120.0);
        canvas.drawPath(
          p,
          Paint()
            ..color = Color(0xff5e7284)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4
            ..strokeCap = StrokeCap.round,
        );
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _VehiclePainter old) =>
      old.vehicle != vehicle || old.twoWheeler != twoWheeler;
}

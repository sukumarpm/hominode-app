import 'package:flutter/material.dart';

enum ParkingIllustrationType { car, twoWheeler, empty }

class ParkingSlotIllustration extends StatelessWidget {
  const ParkingSlotIllustration({
    required this.type,
    super.key,
  });

  final ParkingIllustrationType type;

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 1.8,
    child: CustomPaint(
      painter: _ParkingSlotPainter(type: type),
    ),
  );
}

class _ParkingSlotPainter extends CustomPainter {
  const _ParkingSlotPainter({required this.type});

  final ParkingIllustrationType type;

  @override
  void paint(Canvas canvas, Size size) {
    final slotPaint = Paint()
      ..color = const Color(0xFFE5E7EB)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final fillPaint = Paint()
      ..color = const Color(0xFFF8FAFC)
      ..style = PaintingStyle.fill;
    final slotRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(2, 2, size.width - 4, size.height - 4),
      const Radius.circular(10),
    );
    canvas.drawRRect(slotRect, fillPaint);
    canvas.drawRRect(slotRect, slotPaint);

    final markingPaint = Paint()
      ..color = const Color(0xFFCBD5E1)
      ..strokeWidth = 1.4
      ..style = PaintingStyle.stroke;
    canvas.drawLine(
      Offset(size.width * 0.1, size.height * 0.24),
      Offset(size.width * 0.9, size.height * 0.24),
      markingPaint,
    );
    canvas.drawLine(
      Offset(size.width * 0.1, size.height * 0.76),
      Offset(size.width * 0.9, size.height * 0.76),
      markingPaint,
    );

    switch (type) {
      case ParkingIllustrationType.car:
        _drawCar(canvas, size);
      case ParkingIllustrationType.twoWheeler:
        _drawTwoWheeler(canvas, size);
      case ParkingIllustrationType.empty:
        _drawEmpty(canvas, size);
    }
  }

  void _drawCar(Canvas canvas, Size size) {
    final bodyRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        size.width * 0.26,
        size.height * 0.28,
        size.width * 0.48,
        size.height * 0.44,
      ),
      const Radius.circular(20),
    );
    final bodyPaint = Paint()..color = const Color(0xFF0E4778);
    canvas.drawRRect(bodyRect, bodyPaint);

    final roofRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        size.width * 0.34,
        size.height * 0.36,
        size.width * 0.32,
        size.height * 0.28,
      ),
      const Radius.circular(10),
    );
    canvas.drawRRect(roofRect, Paint()..color = const Color(0xFF1E5B8C));

    final wheelPaint = Paint()..color = const Color(0xFF111827);
    canvas.drawCircle(Offset(size.width * 0.32, size.height * 0.34), 4, wheelPaint);
    canvas.drawCircle(Offset(size.width * 0.68, size.height * 0.34), 4, wheelPaint);
    canvas.drawCircle(Offset(size.width * 0.32, size.height * 0.66), 4, wheelPaint);
    canvas.drawCircle(Offset(size.width * 0.68, size.height * 0.66), 4, wheelPaint);
  }

  void _drawTwoWheeler(Canvas canvas, Size size) {
    final bodyPaint = Paint()..color = const Color(0xFF2D7A53);
    final frame = Path()
      ..moveTo(size.width * 0.35, size.height * 0.32)
      ..quadraticBezierTo(
        size.width * 0.5,
        size.height * 0.22,
        size.width * 0.66,
        size.height * 0.34,
      )
      ..lineTo(size.width * 0.62, size.height * 0.68)
      ..quadraticBezierTo(
        size.width * 0.5,
        size.height * 0.76,
        size.width * 0.38,
        size.height * 0.68,
      )
      ..close();
    canvas.drawPath(frame, bodyPaint);

    final seatPaint = Paint()..color = const Color(0xFF14532D);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          size.width * 0.42,
          size.height * 0.28,
          size.width * 0.16,
          size.height * 0.12,
        ),
        const Radius.circular(6),
      ),
      seatPaint,
    );

    final wheelPaint = Paint()..color = const Color(0xFF111827);
    canvas.drawCircle(Offset(size.width * 0.42, size.height * 0.68), 5, wheelPaint);
    canvas.drawCircle(Offset(size.width * 0.58, size.height * 0.68), 5, wheelPaint);
  }

  void _drawEmpty(Canvas canvas, Size size) {
    final iconPaint = Paint()
      ..color = const Color(0xFF94A3B8)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final center = Offset(size.width * 0.5, size.height * 0.5);
    canvas.drawCircle(center, size.height * 0.16, iconPaint);
    canvas.drawLine(
      Offset(size.width * 0.42, size.height * 0.5),
      Offset(size.width * 0.58, size.height * 0.5),
      iconPaint,
    );
    canvas.drawLine(
      Offset(size.width * 0.5, size.height * 0.42),
      Offset(size.width * 0.5, size.height * 0.58),
      iconPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _ParkingSlotPainter oldDelegate) =>
      oldDelegate.type != type;
}

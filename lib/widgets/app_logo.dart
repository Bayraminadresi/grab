import 'package:material_ui/material_ui.dart';

/// The app mark: a down arrow cut into four "parts" on a teal tile, the way
/// a file is split into ranges.
class AppLogo extends StatelessWidget {
  const AppLogo({super.key, this.size = 96});
  final double size;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: _LogoPainter());
}

class _LogoPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final bg = Paint()..color = const Color(0xFF0E7C7B);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(s * 0.26)),
      bg,
    );
    final bar = Paint()..color = const Color(0xFFE6FFFA);
    final barW = s * 0.09;
    final top = s * 0.2;
    final gap = s * 0.035;
    final colors = [0.55, 0.7, 0.85, 1.0];
    // Four stacked pieces of the arrow's shaft.
    for (var i = 0; i < 4; i++) {
      final y = top + i * (s * 0.07 + gap);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(s / 2 - barW / 2, y, barW, s * 0.07),
          Radius.circular(barW / 3),
        ),
        Paint()..color = bar.color.withValues(alpha: colors[i]),
      );
    }
    final head = Path()
      ..moveTo(s * 0.3, s * 0.56)
      ..lineTo(s * 0.7, s * 0.56)
      ..lineTo(s * 0.5, s * 0.76)
      ..close();
    canvas.drawPath(head, bar);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(s * 0.26, s * 0.8, s * 0.48, s * 0.055),
        Radius.circular(s * 0.03),
      ),
      bar,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

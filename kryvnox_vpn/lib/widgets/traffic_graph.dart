import 'package:flutter/material.dart';

import '../theme.dart';

/// Real-time traffic speed graph shown while the tunnel is active.
/// Displays RX/TX bytes-per-second samples collected every second.
class TrafficGraph extends StatelessWidget {
  final List<int> rxSamples;
  final List<int> txSamples;

  const TrafficGraph({
    super.key,
    required this.rxSamples,
    required this.txSamples,
  });

  @override
  Widget build(BuildContext context) {
    if (rxSamples.isEmpty) {
      return const SizedBox.shrink();
    }
    final max =
        <int>[...rxSamples, ...txSamples].reduce((a, b) => a > b ? a : b);
    final scale = max > 0 ? 120.0 / max : 1.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Traffic',
            style: TextStyle(
                fontSize: 13, fontWeight: FontWeight.bold, color: kBrandCyan)),
        const SizedBox(height: 8),
        SizedBox(
          height: 100,
          child: CustomPaint(
            size: Size(double.infinity, 100),
            painter: TrafficPainter(rxSamples, txSamples, scale),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('RX: ${_fmtGraph(rxSamples.last)}',
                style: const TextStyle(fontSize: 10, color: Colors.white54)),
            Text('TX: ${_fmtGraph(txSamples.last)}',
                style: const TextStyle(fontSize: 10, color: Colors.white54)),
            Text('Peak: ${_fmtGraph(max)}',
                style: const TextStyle(fontSize: 10, color: Colors.white38)),
          ],
        ),
      ],
    );
  }

  String _fmtGraph(int bytes) {
    if (bytes < 1024) return '$bytes B/s';
    if (bytes < 1_048_576) return '${(bytes / 1024).toStringAsFixed(1)} KB/s';
    return '${(bytes / 1_048_576).toStringAsFixed(2)} MB/s';
  }
}

class TrafficPainter extends CustomPainter {
  final List<int> rxSamples;
  final List<int> txSamples;
  final double scale;

  TrafficPainter(this.rxSamples, this.txSamples, this.scale);

  @override
  void paint(Canvas canvas, Size size) {
    final rxPaint = Paint()
      ..color = kBrandCyan
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final txPaint = Paint()
      ..color = kBrandPink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;

    if (rxSamples.isEmpty) return;
    final step = size.width / (rxSamples.length - 1).clamp(1, double.maxFinite);

    void drawPath(List<int> samples, Paint paint) {
      final path = Path();
      for (var i = 0; i < samples.length; i++) {
        final x = i * step;
        final y = size.height - (samples[i] * scale);
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(path, paint);
    }

    drawPath(rxSamples, rxPaint);
    drawPath(txSamples, txPaint);
  }

  @override
  bool shouldRepaint(covariant TrafficPainter old) =>
      old.rxSamples != rxSamples ||
      old.txSamples != txSamples ||
      old.scale != scale;
}

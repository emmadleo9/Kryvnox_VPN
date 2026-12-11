import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

const _cyan = Color(0xFF00E5FF);
const _pink = Color(0xFFFF2D95);

class TrafficStatsSheet extends StatefulWidget {
  const TrafficStatsSheet({required this.loadStats, super.key});

  final Future<Map<String, int>> Function() loadStats;

  @override
  State<TrafficStatsSheet> createState() => _TrafficStatsSheetState();
}

class _TrafficStatsSheetState extends State<TrafficStatsSheet> {
  Timer? _timer;
  DateTime? _lastSampleAt;
  int? _lastRxBytes;
  int? _lastTxBytes;
  int _rxBytes = 0;
  int _txBytes = 0;
  double _rxRate = 0;
  double _txRate = 0;
  String? _error;
  bool _hasData = false;
  bool _sampling = false;
  final List<double> _rxHistory = [];
  final List<double> _txHistory = [];

  @override
  void initState() {
    super.initState();
    _sample();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _sample());
  }

  Future<void> _sample() async {
    if (_sampling) return;
    _sampling = true;
    try {
      final stats = await widget.loadStats();
      final rx = stats['rxBytes']!;
      final tx = stats['txBytes']!;
      final now = DateTime.now();
      var rxRate = 0.0;
      var txRate = 0.0;
      final lastAt = _lastSampleAt;
      final lastRx = _lastRxBytes;
      final lastTx = _lastTxBytes;
      if (lastAt != null && lastRx != null && lastTx != null) {
        final seconds = now.difference(lastAt).inMilliseconds / 1000;
        if (seconds > 0) {
          rxRate = max(0, (rx - lastRx) / seconds);
          txRate = max(0, (tx - lastTx) / seconds);
        }
      }

      _lastSampleAt = now;
      _lastRxBytes = rx;
      _lastTxBytes = tx;
      if (!mounted) return;
      setState(() {
        _rxBytes = rx;
        _txBytes = tx;
        _rxRate = rxRate;
        _txRate = txRate;
        _error = null;
        _hasData = true;
        _append(_rxHistory, rxRate);
        _append(_txHistory, txRate);
      });
     } catch (error) {
       // Keep the last good values on screen for transient failures; the
       // error text is only a status line, never a raw exception dump.
       if (mounted) {
         setState(() => _error = _hasData
             ? 'Stats temporarily unavailable — retrying…'
             : 'No traffic data yet. Connect the tunnel, then reopen this sheet.');
       }
     } finally {
      _sampling = false;
    }
  }

  void _append(List<double> values, double value) {
    values.add(value);
    if (values.length > 30) values.removeAt(0);
  }

  String _formatBytes(int bytes) {
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1000 && unit < units.length - 1) {
      value /= 1000;
      unit++;
    }
    return '${value.toStringAsFixed(unit == 0 ? 0 : 1)} ${units[unit]}';
  }

  String _formatRate(double bytesPerSecond) =>
      '${(bytesPerSecond * 8 / 1000000).toStringAsFixed(2)} Mbps';

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'LIVE TUNNEL STATISTICS',
              style: TextStyle(
                color: _cyan,
                fontSize: 17,
                fontWeight: FontWeight.bold,
                letterSpacing: 1.3,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'Active tunnel totals · payloads are not captured',
              style: TextStyle(color: Colors.white38, fontSize: 12),
            ),
            const SizedBox(height: 18),
            if (_error != null && !_hasData)
              Text(_error!, style: const TextStyle(color: Colors.redAccent))
            else ...[
              Row(
                children: [
                  Expanded(
                    child: _TrafficMetric(
                      label: 'RECEIVED',
                      bytes: _formatBytes(_rxBytes),
                      rate: _formatRate(_rxRate),
                      color: _cyan,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _TrafficMetric(
                      label: 'SENT',
                      bytes: _formatBytes(_txBytes),
                      rate: _formatRate(_txRate),
                      color: _pink,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              AspectRatio(
                aspectRatio: 2.1,
                child: CustomPaint(
                  painter: _TrafficChartPainter(
                    received: List.of(_rxHistory),
                    sent: List.of(_txHistory),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              if (_error != null)
                Text(_error!,
                    style: const TextStyle(color: Colors.orangeAccent, fontSize: 11)),
              const Text(
                'Totals cover the current tunnel session. On sing-box routes they are device-wide since connect, so split-tunnel bypass apps may add a little.',
                style: TextStyle(color: Colors.white38, fontSize: 11),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

class _TrafficMetric extends StatelessWidget {
  const _TrafficMetric({
    required this.label,
    required this.bytes,
    required this.rate,
    required this.color,
  });

  final String label;
  final String bytes;
  final String rate;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(color: color, fontSize: 10)),
          const SizedBox(height: 6),
          Text(
            bytes,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.bold,
            ),
          ),
          Text(rate, style: const TextStyle(color: Colors.white54)),
        ],
      ),
    );
  }
}

class _TrafficChartPainter extends CustomPainter {
  _TrafficChartPainter({required this.received, required this.sent});

  final List<double> received;
  final List<double> sent;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = Colors.white12
      ..strokeWidth = 1;
    for (var line = 0; line < 4; line++) {
      final y = size.height * line / 3;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    final maxValue = [...received, ...sent].fold<double>(
      1,
      (largest, value) => max(largest, value),
    );
    _drawSeries(canvas, size, received, maxValue, _cyan);
    _drawSeries(canvas, size, sent, maxValue, _pink);
  }

  void _drawSeries(
    Canvas canvas,
    Size size,
    List<double> values,
    double maxValue,
    Color color,
  ) {
    if (values.length < 2) return;
    final path = Path();
    for (var index = 0; index < values.length; index++) {
      final x = size.width * index / (values.length - 1);
      final y = size.height -
          (values[index].clamp(0, maxValue) / maxValue) * size.height;
      if (index == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(covariant _TrafficChartPainter oldDelegate) => true;
}

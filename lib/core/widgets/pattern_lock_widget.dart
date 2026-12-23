import 'dart:math' as math;

import 'package:flutter/material.dart';

class PatternLockWidget extends StatefulWidget {
  const PatternLockWidget({
    super.key,
    required this.onCompleted,
    this.size = 250,
    this.hasError = false,
  });

  final ValueChanged<List<int>> onCompleted;
  final double size;
  final bool hasError;

  static String encodePattern(List<int> nodes) => nodes.join('-');

  @override
  State<PatternLockWidget> createState() => _PatternLockWidgetState();
}

class _PatternLockWidgetState extends State<PatternLockWidget> {
  final List<int> _selected = <int>[];
  Offset? _currentOffset;

  Offset _nodeCenter(int index, double dimension) {
    final cell = dimension / 3.0;
    final row = index ~/ 3;
    final col = index % 3;
    return Offset(col * cell + cell / 2.0, row * cell + cell / 2.0);
  }

  int? _intermediateNode(int a, int b) {
    final r1 = a ~/ 3, c1 = a % 3;
    final r2 = b ~/ 3, c2 = b % 3;
    if ((r1 + r2).isEven && (c1 + c2).isEven) {
      return ((r1 + r2) ~/ 2) * 3 + ((c1 + c2) ~/ 2);
    }
    return null;
  }

  void _checkHit(Offset localPos) {
    final threshold = widget.size / 7.2;
    for (var i = 0; i < 9; i++) {
      if (_selected.contains(i)) continue;
      final center = _nodeCenter(i, widget.size);
      final dist = math.sqrt(
        math.pow(localPos.dx - center.dx, 2) +
            math.pow(localPos.dy - center.dy, 2),
      );
      if (dist <= threshold) {
        if (_selected.isNotEmpty) {
          final mid = _intermediateNode(_selected.last, i);
          if (mid != null && !_selected.contains(mid)) {
            _selected.add(mid);
          }
        }
        _selected.add(i);
        break;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final activeColor = widget.hasError ? scheme.error : scheme.primary;
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (details) {
          setState(() {
            _selected.clear();
            _currentOffset = details.localPosition;
            _checkHit(details.localPosition);
          });
        },
        onPanUpdate: (details) {
          setState(() {
            _currentOffset = details.localPosition;
            _checkHit(details.localPosition);
          });
        },
        onPanEnd: (_) {
          final completed = List<int>.from(_selected);
          setState(() {
            _currentOffset = null;
            _selected.clear();
          });
          if (completed.isNotEmpty) {
            widget.onCompleted(completed);
          }
        },
        child: CustomPaint(
          painter: _PatternPainter(
            selected: _selected,
            currentOffset: _currentOffset,
            activeColor: activeColor,
            inactiveColor: scheme.outline,
          ),
        ),
      ),
    );
  }
}

class _PatternPainter extends CustomPainter {
  _PatternPainter({
    required this.selected,
    required this.currentOffset,
    required this.activeColor,
    required this.inactiveColor,
  });

  final List<int> selected;
  final Offset? currentOffset;
  final Color activeColor;
  final Color inactiveColor;

  Offset _center(int index, Size size) {
    final cellW = size.width / 3.0;
    final cellH = size.height / 3.0;
    return Offset(
      (index % 3) * cellW + cellW / 2.0,
      (index ~/ 3) * cellH + cellH / 2.0,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final linePaint = Paint()
      ..color = activeColor.withValues(alpha: 0.78)
      ..strokeWidth = 5.5
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    if (selected.isNotEmpty) {
      for (var i = 0; i < selected.length - 1; i++) {
        canvas.drawLine(
          _center(selected[i], size),
          _center(selected[i + 1], size),
          linePaint,
        );
      }
      if (currentOffset != null) {
        canvas.drawLine(
          _center(selected.last, size),
          currentOffset!,
          linePaint,
        );
      }
    }

    final radius = math.min(size.width, size.height) / 11.0;
    final ringPaint = Paint()
      ..color = activeColor.withValues(alpha: 0.20)
      ..style = PaintingStyle.fill;
    final activeDotPaint = Paint()
      ..color = activeColor
      ..style = PaintingStyle.fill;
    final inactiveDotPaint = Paint()
      ..color = inactiveColor.withValues(alpha: 0.65)
      ..style = PaintingStyle.fill;

    for (var i = 0; i < 9; i++) {
      final c = _center(i, size);
      if (selected.contains(i)) {
        canvas.drawCircle(c, radius * 1.25, ringPaint);
        canvas.drawCircle(c, radius * 0.48, activeDotPaint);
      } else {
        canvas.drawCircle(c, radius * 0.36, inactiveDotPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PatternPainter oldDelegate) => true;
}

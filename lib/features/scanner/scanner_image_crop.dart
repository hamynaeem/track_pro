import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

Uint8List autoCropScannedPage(Uint8List bytes) {
  final source = img.decodeImage(bytes);
  if (source == null || source.width < 40 || source.height < 40) return bytes;

  final samplePoints = [
    (source.width ~/ 50, source.height ~/ 50),
    (source.width - source.width ~/ 50 - 1, source.height ~/ 50),
    (source.width ~/ 50, source.height - source.height ~/ 50 - 1),
    (
      source.width - source.width ~/ 50 - 1,
      source.height - source.height ~/ 50 - 1,
    ),
  ];
  final samples = samplePoints.map((point) {
    final pixel = source.getPixel(point.$1, point.$2);
    return [pixel.r.toDouble(), pixel.g.toDouble(), pixel.b.toDouble()];
  }).toList();
  final background = List<double>.generate(
    3,
    (channel) =>
        samples.map((sample) => sample[channel]).reduce((a, b) => a + b) /
        samples.length,
  );
  final cornerSpread = samples
      .map((sample) => _colorDistance(sample, background))
      .reduce((a, b) => math.max(a, b));
  if (cornerSpread > 48) return bytes;

  final step = math.max(1, math.max(source.width, source.height) ~/ 700);
  var minX = source.width;
  var minY = source.height;
  var maxX = -1;
  var maxY = -1;
  var foregroundSamples = 0;
  for (var y = 0; y < source.height; y += step) {
    for (var x = 0; x < source.width; x += step) {
      final pixel = source.getPixel(x, y);
      final color = [
        pixel.r.toDouble(),
        pixel.g.toDouble(),
        pixel.b.toDouble(),
      ];
      if (_colorDistance(color, background) > 52) {
        foregroundSamples++;
        minX = math.min(minX, x);
        minY = math.min(minY, y);
        maxX = math.max(maxX, x);
        maxY = math.max(maxY, y);
      }
    }
  }
  if (maxX <= minX || maxY <= minY) return bytes;

  final width = maxX - minX;
  final height = maxY - minY;
  final areaRatio = width * height / (source.width * source.height);
  final boundingSamples = ((width ~/ step) + 1) * ((height ~/ step) + 1);
  final foregroundCoverage = foregroundSamples / boundingSamples;
  if (areaRatio < 0.3 || areaRatio > 0.98 || foregroundCoverage < 0.45) {
    return bytes;
  }

  final marginX = math.max(2, (width * 0.015).round());
  final marginY = math.max(2, (height * 0.015).round());
  final left = math.max(0, minX - marginX);
  final top = math.max(0, minY - marginY);
  final right = math.min(source.width, maxX + marginX);
  final bottom = math.min(source.height, maxY + marginY);
  final cropped = img.copyCrop(
    source,
    x: left,
    y: top,
    width: right - left,
    height: bottom - top,
  );
  return Uint8List.fromList(img.encodeJpg(cropped, quality: 92));
}

double _colorDistance(List<double> a, List<double> b) {
  final red = a[0] - b[0];
  final green = a[1] - b[1];
  final blue = a[2] - b[2];
  return math.sqrt(red * red + green * green + blue * blue);
}

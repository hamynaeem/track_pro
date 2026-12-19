import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:track_pro/features/scanner/scanner_image_crop.dart';

void main() {
  test('scanner crops a page when its background has clear contrast', () {
    final image = img.Image(width: 500, height: 700);
    img.fill(image, color: img.ColorRgb8(24, 30, 36));
    img.fillRect(
      image,
      x1: 60,
      y1: 70,
      x2: 440,
      y2: 630,
      color: img.ColorRgb8(245, 245, 245),
    );
    final bytes = Uint8List.fromList(img.encodeJpg(image));

    final cropped = img.decodeImage(autoCropScannedPage(bytes))!;

    expect(cropped.width, lessThan(500));
    expect(cropped.height, lessThan(700));
    expect(cropped.width, greaterThan(350));
    expect(cropped.height, greaterThan(500));
  });

  test('scanner keeps the original when no reliable boundary is detected', () {
    final image = img.Image(width: 320, height: 480);
    img.fill(image, color: img.ColorRgb8(245, 245, 245));
    final bytes = Uint8List.fromList(img.encodeJpg(image));

    expect(autoCropScannedPage(bytes), same(bytes));
  });

  test('scanner does not crop page text as if it were the page boundary', () {
    final image = img.Image(width: 500, height: 700);
    img.fill(image, color: img.ColorRgb8(245, 245, 245));
    for (var y = 110; y < 570; y += 42) {
      img.fillRect(
        image,
        x1: 90,
        y1: y,
        x2: 410,
        y2: y + 6,
        color: img.ColorRgb8(20, 20, 20),
      );
    }
    final bytes = Uint8List.fromList(img.encodeJpg(image));

    expect(autoCropScannedPage(bytes), same(bytes));
  });
}

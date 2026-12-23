import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../database/app_database.dart';

String formatBytes(int bytes, {int decimals = 1}) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unitIndex = 0;
  while (value >= 1024 && unitIndex < units.length - 1) {
    value /= 1024;
    unitIndex++;
  }
  if (unitIndex == 0) return '$bytes B';
  return '${value.toStringAsFixed(decimals)} ${units[unitIndex]}';
}

String formatShortDate(DateTime value) {
  final y = value.year.toString().padLeft(4, '0');
  final m = value.month.toString().padLeft(2, '0');
  final d = value.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

String formatDateTimeShort(DateTime value) {
  final date = formatShortDate(value);
  final h = value.hour.toString().padLeft(2, '0');
  final min = value.minute.toString().padLeft(2, '0');
  return '$date $h:$min';
}

File resolveVaultFile(Directory docsDir, String relativePath) {
  final segments = relativePath
      .split(RegExp(r'[\\/]+'))
      .where((s) => s.isNotEmpty)
      .toList();
  return File(p.joinAll([docsDir.path, ...segments]));
}

IconData iconForDocument(DocumentRow doc) {
  if (doc.isPdf) return Icons.picture_as_pdf_rounded;
  if (doc.isImage) return Icons.image_rounded;
  final fmt = doc.formatLabel;
  if (fmt == 'DOC' || fmt == 'DOCX' || fmt == 'ODT' || fmt == 'RTF') {
    return Icons.article_rounded;
  }
  if (fmt == 'XLS' || fmt == 'XLSX' || fmt == 'ODS' || fmt == 'CSV') {
    return Icons.table_chart_rounded;
  }
  if (fmt == 'PPT' || fmt == 'PPTX' || fmt == 'ODP') {
    return Icons.slideshow_rounded;
  }
  if (fmt == 'TXT' || fmt == 'MD' || fmt == 'JSON') {
    return Icons.notes_rounded;
  }
  if (fmt == 'ZIP') return Icons.folder_zip_rounded;
  if (doc.isScanned) return Icons.document_scanner_rounded;
  return Icons.insert_drive_file_rounded;
}

Color colorForDocument(DocumentRow doc) {
  if (doc.isPdf) return const Color(0xFFD9383A);
  if (doc.isImage) return const Color(0xFF2B8A6E);
  final fmt = doc.formatLabel;
  if (fmt == 'DOC' || fmt == 'DOCX' || fmt == 'ODT' || fmt == 'RTF') {
    return const Color(0xFF2B579A);
  }
  if (fmt == 'XLS' || fmt == 'XLSX' || fmt == 'ODS' || fmt == 'CSV') {
    return const Color(0xFF217346);
  }
  if (fmt == 'PPT' || fmt == 'PPTX' || fmt == 'ODP') {
    return const Color(0xFFD24726);
  }
  if (fmt == 'TXT' || fmt == 'MD' || fmt == 'JSON') {
    return const Color(0xFF5C6B8A);
  }
  return const Color(0xFF5B63B7);
}

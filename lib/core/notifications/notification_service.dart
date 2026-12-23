import 'dart:async';

import 'package:flutter/services.dart';

class NotificationTapEvent {
  const NotificationTapEvent({required this.target, this.docId});

  final String target;
  final int? docId;
}

class NotificationService {
  NotificationService() {
    _channel.setMethodCallHandler(_handleNativeCallback);
  }

  static const MethodChannel _channel = MethodChannel(
    'com.privatevault/notifications',
  );

  static const int backupProgressId = 6200;

  final StreamController<NotificationTapEvent> _tapController =
      StreamController<NotificationTapEvent>.broadcast();

  Stream<NotificationTapEvent> get onNotificationTap => _tapController.stream;

  Future<dynamic> _handleNativeCallback(MethodCall call) async {
    if (call.method == 'onNotificationTap') {
      final map = call.arguments;
      if (map is Map) {
        final target = map['target'] as String?;
        final docId = map['docId'] as int?;
        if (target != null && target.isNotEmpty) {
          _tapController.add(NotificationTapEvent(target: target, docId: docId));
        }
      }
    }
  }

  Future<NotificationTapEvent?> consumeInitialNavigationTarget() async {
    try {
      final res = await _channel.invokeMethod<Map<Object?, Object?>>(
        'consumeInitialNavTarget',
      );
      if (res == null) return null;
      final target = res['target'] as String?;
      if (target == null || target.isEmpty) return null;
      return NotificationTapEvent(
        target: target,
        docId: res['docId'] as int?,
      );
    } catch (_) {
      return null;
    }
  }

  Future<bool> areNotificationsEnabled() async {
    try {
      return (await _channel.invokeMethod<bool>('areNotificationsEnabled')) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestPermissionIfNeeded() async {
    try {
      return (await _channel.invokeMethod<bool>('requestPermission')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> showProgress({
    required int id,
    required String category,
    required String title,
    required String description,
    String? fileName,
    required String status,
    required int progress,
    int maxProgress = 100,
    bool indeterminate = false,
    required String navTarget,
  }) async {
    try {
      await _channel.invokeMethod<void>('showProgress', {
        'id': id,
        'category': category,
        'title': title,
        'description': description,
        'fileName': fileName,
        'status': status,
        'progress': progress,
        'maxProgress': maxProgress,
        'indeterminate': indeterminate,
        'navTarget': navTarget,
      });
    } catch (_) {}
  }

  Future<void> showStatus({
    required int id,
    required String category,
    required String title,
    required String description,
    String? fileName,
    required String status,
    required String navTarget,
    int? docId,
  }) async {
    try {
      await _channel.invokeMethod<void>('showStatus', {
        'id': id,
        'category': category,
        'title': title,
        'description': description,
        'fileName': fileName,
        'status': status,
        'navTarget': navTarget,
        'docId': docId,
      });
    } catch (_) {}
  }

  Future<void> cancel(int id) async {
    try {
      await _channel.invokeMethod<void>('cancel', {'id': id});
    } catch (_) {}
  }

  // --- Domain Notification Helpers ---
  int uploadNotificationId(int uploadId) => 5200 + (uploadId % 900);

  Future<void> notifyUploadProgress({
    required int uploadId,
    required String fileName,
    required int percent,
    required String description,
  }) => showProgress(
    id: uploadNotificationId(uploadId),
    category: 'upload',
    title: 'Uploading Document',
    description: description,
    fileName: fileName,
    status: 'Uploading ($percent%)',
    progress: percent,
    navTarget: 'uploads',
  );

  Future<void> notifyUploadCompleted({
    required int uploadId,
    required String fileName,
    required String description,
    int? docId,
    bool isImage = false,
  }) => showStatus(
    id: uploadNotificationId(uploadId),
    category: 'upload',
    title: 'Upload Complete',
    description: description,
    fileName: fileName,
    status: 'Completed',
    navTarget: docId != null
        ? 'document:$docId'
        : (isImage ? 'images' : 'documents'),
    docId: docId,
  );

  Future<void> notifyUploadFailed({
    required int uploadId,
    required String fileName,
    required String error,
  }) => showStatus(
    id: uploadNotificationId(uploadId),
    category: 'upload',
    title: 'Upload Failed',
    description: error,
    fileName: fileName,
    status: 'Failed — Tap to retry',
    navTarget: 'uploads',
  );

  Future<void> notifyBackupStarted({required String description}) =>
      showProgress(
        id: backupProgressId,
        category: 'backup',
        title: 'Backup in Progress',
        description: description,
        status: 'Starting...',
        progress: 5,
        navTarget: 'backups',
      );

  Future<void> notifyBackupProgress({
    required int percent,
    required String stage,
  }) => showProgress(
    id: backupProgressId,
    category: 'backup',
    title: 'Creating Encrypted Backup',
    description: stage,
    status: '$percent%',
    progress: percent,
    navTarget: 'backups',
  );

  Future<void> notifyBackupCompleted({
    required String fileName,
    required String description,
  }) => showStatus(
    id: backupProgressId,
    category: 'backup',
    title: 'Backup Complete',
    description: description,
    fileName: fileName,
    status: 'Verified & Saved',
    navTarget: 'backups',
  );

  Future<void> notifyBackupFailed({required String error}) => showStatus(
    id: backupProgressId,
    category: 'backup',
    title: 'Backup Failed',
    description: error,
    status: 'Failed',
    navTarget: 'backups',
  );

  Future<void> notifyRestoreCompleted({required String description}) =>
      showStatus(
        id: backupProgressId + 1,
        category: 'backup',
        title: 'Files Restored',
        description: description,
        status: 'Restored',
        navTarget: 'documents',
      );

  Future<void> notifyRestoreFailed({required String error}) => showStatus(
    id: backupProgressId + 1,
    category: 'backup',
    title: 'Restore Failed',
    description: error,
    status: 'Failed',
    navTarget: 'backups',
  );

  void dispose() {
    _tapController.close();
  }
}

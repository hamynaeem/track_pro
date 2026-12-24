package com.example.track_pro

import android.Manifest
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.Drawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.os.StatFs
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Log
import android.util.Xml
import android.view.WindowManager
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import org.xmlpull.v1.XmlPullParser
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.security.MessageDigest
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Executors
import java.util.zip.ZipInputStream

class MainActivity : FlutterFragmentActivity() {
    private val nativeImportChannelName = "com.privatevault/native_file_import"
    private val deviceStorageChannelName = "com.privatevault/device_storage"
    private val appLockChannelName = "com.privatevault/applock"
    private val notificationsChannelName = "com.privatevault/notifications"
    private val shareReceiverChannelName = "com.privatevault/share_receiver"

    private val backgroundExecutor = Executors.newFixedThreadPool(3)
    private val shareStagingLock = Any()

    private var notificationsChannel: MethodChannel? = null
    private var shareReceiverChannel: MethodChannel? = null

    private var pendingImportResult: MethodChannel.Result? = null
    private var pendingImportMode: String? = null
    private var pendingStoragePermResult: MethodChannel.Result? = null
    private var pendingNotifPermResult: MethodChannel.Result? = null

    private var pendingNavTarget: Map<String, Any?>? = null
    private val processedIntentKeys = HashSet<String>()

    private val storagePermLauncher: ActivityResultLauncher<Array<String>> =
        registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
            val pending = pendingStoragePermResult
            pendingStoragePermResult = null
            pending?.success(buildStoragePermissionMap())
        }

    private val notificationPermLauncher: ActivityResultLauncher<String> =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            val pending = pendingNotifPermResult
            pendingNotifPermResult = null
            pending?.success(granted)
        }

    private val documentPicker: ActivityResultLauncher<Intent> =
        registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { activityResult ->
            val result = pendingImportResult
            pendingImportResult = null
            val mode = pendingImportMode
            pendingImportMode = null
            if (result == null) return@registerForActivityResult
            if (activityResult.resultCode != RESULT_OK) {
                result.success(
                    mapOf(
                        "cancelled" to true,
                        "files" to emptyList<Any>(),
                        "errors" to emptyList<String>(),
                    ),
                )
                return@registerForActivityResult
            }
            val data = activityResult.data
            val uris = mutableListOf<Uri>()
            data?.data?.let(uris::add)
            data?.clipData?.let { clip ->
                uris.clear()
                for (index in 0 until clip.itemCount) uris.add(clip.getItemAt(index).uri)
            }
            if (uris.isEmpty()) {
                result.success(
                    mapOf(
                        "cancelled" to false,
                        "files" to emptyList<Any>(),
                        "errors" to listOf("No file was selected"),
                    ),
                )
                return@registerForActivityResult
            }
            backgroundExecutor.execute {
                try {
                    val imported = importUris(uris, mode)
                    runOnUiThread { result.success(imported) }
                } catch (error: Exception) {
                    runOnUiThread {
                        result.error(
                            "import_failed",
                            error.message ?: "Could not import selected files",
                            null,
                        )
                    }
                }
            }
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        AppNotificationHelper.ensureChannels(this)
        AppLockMonitorService.syncServiceState(this)
        handleIncomingIntent(intent, fromNewIntent = false)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent, fromNewIntent = true)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // 1. SAF Document Picker Channel
        MethodChannel(messenger, nativeImportChannelName).setMethodCallHandler { call, result ->
            if (call.method != "pickAndImportFiles") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            if (pendingImportResult != null) {
                result.error("picker_busy", "A file import is already in progress", null)
                return@setMethodCallHandler
            }
            pendingImportResult = result
                val allowMultiple = call.argument<Boolean>("allowMultiple") ?: true
                val mode = call.argument<String>("mode")
                val userScope = sanitizeScope(call.argument<String>("userScope"))
                pendingImportMode = if (mode == null) "doc|$userScope" else "$mode|$userScope"
            val pickerIntent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, allowMultiple)
                if (mode != "backup" && mode != "csv") {
                    putExtra(Intent.EXTRA_MIME_TYPES, supportedMimeTypes)
                }
            }
            try {
                documentPicker.launch(pickerIntent)
            } catch (error: Exception) {
                pendingImportResult = null
                pendingImportMode = null
                result.error("picker_unavailable", error.message, null)
            }
        }

        // 2. Device Storage, Downloads & Office Preview Channel
        MethodChannel(messenger, deviceStorageChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "getStoragePermissionsStatus" -> result.success(buildStoragePermissionMap())
                "requestStoragePermissions" -> {
                    if (pendingStoragePermResult != null) {
                        result.success(buildStoragePermissionMap())
                        return@setMethodCallHandler
                    }
                    val perms = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        arrayOf(Manifest.permission.READ_MEDIA_IMAGES)
                    } else {
                        arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
                    }
                    pendingStoragePermResult = result
                    storagePermLauncher.launch(perms)
                }
                "openAllFilesAccessSettings" -> {
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            startActivity(
                                Intent(
                                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                                    Uri.parse("package:$packageName"),
                                ),
                            )
                        }
                        result.success(true)
                    } catch (_: Exception) {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            runCatching {
                                startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
                            }
                        }
                        result.success(false)
                    }
                }
                "scanDeviceDocuments" -> {
                    val userScope = sanitizeScope(call.argument<String>("userScope"))
                    backgroundExecutor.execute {
                        try {
                            val discovered = scanDeviceStorageForDocuments(userScope)
                            runOnUiThread { result.success(discovered) }
                        } catch (error: Exception) {
                            runOnUiThread {
                                result.error("scan_failed", error.message, null)
                            }
                        }
                    }
                }
                "getGalleryAlbums" -> {
                    backgroundExecutor.execute {
                        try {
                            val albums = queryGalleryAlbums()
                            runOnUiThread { result.success(albums) }
                        } catch (error: Exception) {
                            runOnUiThread {
                                result.error("albums_failed", error.message, null)
                            }
                        }
                    }
                }
                "saveToDownloads" -> {
                    val sourcePath = call.argument<String>("sourcePath") ?: ""
                    val displayName = call.argument<String>("displayName") ?: "document"
                    val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
                    val docId = call.argument<Int>("docId")
                    backgroundExecutor.execute {
                        try {
                            val savedLocation = saveVaultFileToDownloads(
                                sourcePath = sourcePath,
                                displayName = displayName,
                                mimeType = mimeType,
                                docId = docId,
                            )
                            runOnUiThread { result.success(savedLocation) }
                        } catch (error: Exception) {
                            AppNotificationHelper.showStatusNotification(
                                context = this,
                                notificationId = 7100 + (displayName.hashCode() and 0x7FF),
                                category = "download",
                                title = "Download Failed",
                                description = error.message ?: "Could not save file to Downloads",
                                fileName = displayName,
                                status = "Failed",
                                navTarget = "documents",
                            )
                            runOnUiThread {
                                result.error("download_failed", error.message, null)
                            }
                        }
                    }
                }
                "extractOfficeText" -> {
                    val filePath = call.argument<String>("filePath") ?: ""
                    backgroundExecutor.execute {
                        val text = runCatching { extractOfficeXmlText(File(filePath)) }.getOrNull()
                        runOnUiThread { result.success(text) }
                    }
                }
                "getDeviceStorageStats" -> {
                    backgroundExecutor.execute {
                        val stats = computeDeviceAndAppStorageStats()
                        runOnUiThread { result.success(stats) }
                    }
                }
                "clearAppCache" -> {
                    backgroundExecutor.execute {
                        runCatching { cacheDir?.listFiles()?.forEach { it.deleteRecursively() } }
                        runOnUiThread { result.success(true) }
                    }
                }
                "setScreenshotProtection" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    if (enabled) {
                        window.setFlags(
                            WindowManager.LayoutParams.FLAG_SECURE,
                            WindowManager.LayoutParams.FLAG_SECURE,
                        )
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // 3. AppLock Channel
        MethodChannel(messenger, appLockChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "getPermissionsStatus" -> {
                    result.success(
                        mapOf(
                            "usageAccessGranted" to AppLockMonitorService.hasUsageAccess(this),
                            "overlayGranted" to Settings.canDrawOverlays(this),
                            "notificationsGranted" to AppNotificationHelper.canPostNotifications(this),
                            "serviceRunning" to AppLockMonitorService.isRunning,
                        ),
                    )
                }
                "openUsageAccessSettings" -> {
                    runCatching {
                        startActivity(
                            Intent(
                                Settings.ACTION_USAGE_ACCESS_SETTINGS,
                                Uri.parse("package:$packageName"),
                            ),
                        )
                    }.onFailure {
                        runCatching { startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS)) }
                    }
                    result.success(true)
                }
                "openOverlaySettings" -> {
                    runCatching {
                        startActivity(
                            Intent(
                                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                Uri.parse("package:$packageName"),
                            ),
                        )
                    }.onFailure {
                        runCatching { startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION)) }
                    }
                    result.success(true)
                }
                "requestNotificationPermission" -> {
                    requestPostNotificationsIfNeeded(result)
                }
                "getInstalledApps" -> {
                    backgroundExecutor.execute {
                        val apps = queryLaunchableApps()
                        runOnUiThread { result.success(apps) }
                    }
                }
                "updateConfig" -> {
                    val prefs = getSharedPreferences(
                        AppLockMonitorService.PREFS_NAME,
                        Context.MODE_PRIVATE,
                    )
                    val prevEnabled = prefs.getBoolean(AppLockMonitorService.KEY_ENABLED, false)
                    val prevLocked = prefs.getStringSet(
                        AppLockMonitorService.KEY_LOCKED_PACKAGES,
                        emptySet(),
                    ) ?: emptySet()

                    val enabled = call.argument<Boolean>("enabled") ?: false
                    val lockMethod = call.argument<String>("lockMethod") ?: "pin"
                    val secretHash = call.argument<String>("secretHash") ?: ""
                    val secretSalt = call.argument<String>("secretSalt") ?: ""
                    val biometricEnabled = call.argument<Boolean>("biometricEnabled") ?: false
                    val relockImmediately = call.argument<Boolean>("relockImmediately") ?: true
                    val lockedList = call.argument<List<String>>("lockedPackages") ?: emptyList()
                    val nextSet = lockedList.toSet()

                    prefs.edit()
                        .putBoolean(AppLockMonitorService.KEY_ENABLED, enabled)
                        .putString(AppLockMonitorService.KEY_LOCK_METHOD, lockMethod)
                        .putString(AppLockMonitorService.KEY_SECRET_HASH, secretHash)
                        .putString(AppLockMonitorService.KEY_SECRET_SALT, secretSalt)
                        .putBoolean(AppLockMonitorService.KEY_BIOMETRIC_ENABLED, biometricEnabled)
                        .putBoolean(AppLockMonitorService.KEY_RELOCK_IMMEDIATELY, relockImmediately)
                        .putStringSet(AppLockMonitorService.KEY_LOCKED_PACKAGES, nextSet)
                        .apply()
                    AppLockMonitorService.syncServiceState(this)

                    if (enabled != prevEnabled || nextSet.size != prevLocked.size) {
                        val statusLabel = if (enabled) "Protection Active" else "Protection Paused"
                        AppNotificationHelper.showStatusNotification(
                            context = this,
                            notificationId = 8800,
                            category = "applock",
                            title = "AppLock Updated",
                            description = "${nextSet.size} application(s) configured (${lockMethod.uppercase(Locale.ROOT)} lock).",
                            fileName = null,
                            status = statusLabel,
                            navTarget = "applock",
                        )
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // 4. Real Android Notifications & Deep-Link Tap Routing Channel
        val notifChan = MethodChannel(messenger, notificationsChannelName)
        notificationsChannel = notifChan
        notifChan.setMethodCallHandler { call, result ->
            when (call.method) {
                "areNotificationsEnabled" -> {
                    result.success(AppNotificationHelper.canPostNotifications(this))
                }
                "requestPermission" -> {
                    requestPostNotificationsIfNeeded(result)
                }
                "showProgress" -> {
                    val id = call.argument<Int>("id") ?: 5000
                    val category = call.argument<String>("category") ?: "upload"
                    val title = call.argument<String>("title") ?: "PrivateVault"
                    val description = call.argument<String>("description") ?: ""
                    val fileName = call.argument<String>("fileName")
                    val status = call.argument<String>("status") ?: "In progress"
                    val progress = call.argument<Int>("progress") ?: 0
                    val maxProgress = call.argument<Int>("maxProgress") ?: 100
                    val indeterminate = call.argument<Boolean>("indeterminate") ?: false
                    val navTarget = call.argument<String>("navTarget") ?: "uploads"
                    AppNotificationHelper.showProgressNotification(
                        context = this,
                        notificationId = id,
                        category = category,
                        title = title,
                        description = description,
                        fileName = fileName,
                        status = status,
                        progress = progress,
                        maxProgress = maxProgress,
                        indeterminate = indeterminate,
                        navTarget = navTarget,
                    )
                    result.success(true)
                }
                "showStatus" -> {
                    val id = call.argument<Int>("id") ?: 5100
                    val category = call.argument<String>("category") ?: "upload"
                    val title = call.argument<String>("title") ?: "PrivateVault"
                    val description = call.argument<String>("description") ?: ""
                    val fileName = call.argument<String>("fileName")
                    val status = call.argument<String>("status") ?: "Completed"
                    val navTarget = call.argument<String>("navTarget") ?: "documents"
                    val docId = call.argument<Int>("docId")
                    AppNotificationHelper.showStatusNotification(
                        context = this,
                        notificationId = id,
                        category = category,
                        title = title,
                        description = description,
                        fileName = fileName,
                        status = status,
                        navTarget = navTarget,
                        docId = docId,
                    )
                    result.success(true)
                }
                "cancel" -> {
                    val id = call.argument<Int>("id") ?: 0
                    AppNotificationHelper.cancel(this, id)
                    result.success(true)
                }
                "consumeInitialNavTarget" -> {
                    val current = pendingNavTarget
                    pendingNavTarget = null
                    result.success(current)
                }
                else -> result.notImplemented()
            }
        }

        // 5. Android Sharesheet Receiver Channel
        val shareChan = MethodChannel(messenger, shareReceiverChannelName)
        shareReceiverChannel = shareChan
        shareChan.setMethodCallHandler { call, result ->
            when (call.method) {
                "getPendingSharedFiles" -> {
                    backgroundExecutor.execute {
                        val pending = readPendingSharedManifest()
                        runOnUiThread { result.success(pending) }
                    }
                }
                "removePendingSharedFiles" -> {
                    val ids = call.argument<List<String>>("ids") ?: emptyList()
                    val deleteStagedDiskFiles = call.argument<Boolean>("deleteFiles") ?: true
                    backgroundExecutor.execute {
                        removeStagedItems(ids.toSet(), deleteStagedDiskFiles)
                        runOnUiThread { result.success(true) }
                    }
                }
                "clearAllPendingSharedFiles" -> {
                    val deleteStagedDiskFiles = call.argument<Boolean>("deleteFiles") ?: true
                    backgroundExecutor.execute {
                        clearAllStagedItems(deleteStagedDiskFiles)
                        runOnUiThread { result.success(true) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        backgroundExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun requestPostNotificationsIfNeeded(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(
                    this,
                    Manifest.permission.POST_NOTIFICATIONS,
                ) == PackageManager.PERMISSION_GRANTED
            ) {
                result.success(true)
                return
            }
            if (pendingNotifPermResult == null) {
                pendingNotifPermResult = result
                notificationPermLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
            } else {
                result.success(false)
            }
        } else {
            result.success(true)
        }
    }

    /**
     * Handles both notification deep-link taps and Android Sharesheet intents
     * (`ACTION_SEND` and `ACTION_SEND_MULTIPLE`) whether cold-started or already running.
     */
    private fun handleIncomingIntent(incoming: Intent?, fromNewIntent: Boolean) {
        if (incoming == null) return

        // 1. Check notification tap navigation extras
        val navTarget = incoming.getStringExtra(AppNotificationHelper.EXTRA_NAV_TARGET)
        if (!navTarget.isNullOrBlank()) {
            val docId = incoming.getIntExtra(AppNotificationHelper.EXTRA_DOC_ID, -1)
            val payload = mapOf(
                "target" to navTarget,
                "docId" to if (docId > 0) docId else null,
            )
            incoming.removeExtra(AppNotificationHelper.EXTRA_NAV_TARGET)
            incoming.removeExtra(AppNotificationHelper.EXTRA_DOC_ID)
            if (fromNewIntent && notificationsChannel != null) {
                runOnUiThread {
                    notificationsChannel?.invokeMethod("onNotificationTap", payload)
                }
            } else {
                pendingNavTarget = payload
            }
        }

        // 2. Check Android Sharesheet ACTION_SEND / ACTION_SEND_MULTIPLE
        val action = incoming.action
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) {
            return
        }

        val uris = extractSharedUris(incoming)
        val sharedText = if (uris.isEmpty()) incoming.getStringExtra(Intent.EXTRA_TEXT) else null
        if (uris.isEmpty() && sharedText.isNullOrBlank()) {
            return
        }

        val dedupeSignature = "${action}|${uris.joinToString(",")}|${sharedText?.hashCode() ?: 0}|${incoming.flags}"
        if (!fromNewIntent && !processedIntentKeys.add(dedupeSignature)) {
            return
        }
        // Clear action on stored intent so config changes (rotation) don't re-stage the same share intent
        incoming.action = Intent.ACTION_MAIN

        // Immediately stage shared streams on background thread while temporary URI permission is active
        backgroundExecutor.execute {
            val stagedBatch = stageIncomingSharedContent(uris, sharedText, incoming.type)
            runOnUiThread {
                shareReceiverChannel?.invokeMethod("onSharedFilesReceived", stagedBatch)
            }
        }
    }

    private fun extractSharedUris(intent: Intent): List<Uri> {
        val collected = LinkedHashMap<String, Uri>()
        if (intent.action == Intent.ACTION_SEND) {
            val single: Uri? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            }
            if (single != null) {
                collected[single.toString()] = single
            }
        } else if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            val list: List<Uri>? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
            }
            list?.forEach { uri -> collected[uri.toString()] = uri }
        }

        // Also inspect ClipData (used by Google Photos, Gallery, and FileProvider shares)
        intent.clipData?.let { clip ->
            for (i in 0 until clip.itemCount) {
                val uri = clip.getItemAt(i)?.uri
                if (uri != null) {
                    collected[uri.toString()] = uri
                }
            }
        }
        return collected.values.toList()
    }

    private fun sharedStagingRoot(): File {
        val appFlutterDir = applicationContext.getDir("flutter", MODE_PRIVATE)
        val dir = File(appFlutterDir, "shared_staging")
        if (!dir.exists()) dir.mkdirs()
        return dir
    }

    private fun pendingManifestFile(): File = File(sharedStagingRoot(), "pending_shared.json")

    private fun stageIncomingSharedContent(
        uris: List<Uri>,
        sharedText: String?,
        intentMimeHint: String?,
    ): Map<String, Any> {
        val batchId = UUID.randomUUID().toString().substring(0, 8)
        val batchDir = File(sharedStagingRoot(), batchId).apply { mkdirs() }
        val newlyStaged = mutableListOf<Map<String, Any>>()
        val errors = mutableListOf<String>()

        if (uris.isEmpty() && !sharedText.isNullOrBlank()) {
            runCatching {
                val id = UUID.randomUUID().toString()
                val fileName = "Shared_Note_${System.currentTimeMillis()}.txt"
                val outFile = File(batchDir, fileName)
                val bytes = sharedText.toByteArray(Charsets.UTF_8)
                outFile.writeBytes(bytes)
                val sha256 = MessageDigest.getInstance("SHA-256")
                    .digest(bytes)
                    .joinToString("") { "%02x".format(it) }
                newlyStaged += mapOf(
                    "id" to id,
                    "batchId" to batchId,
                    "originalName" to fileName,
                    "stagedPath" to outFile.absolutePath,
                    "mimeType" to "text/plain",
                    "extension" to "txt",
                    "category" to "Other",
                    "sizeBytes" to bytes.size.toLong(),
                    "sha256" to sha256,
                    "receivedAtMs" to System.currentTimeMillis(),
                )
            }.onFailure { err ->
                errors += (err.message ?: "Could not read shared text")
            }
        }

        for (uri in uris) {
            try {
                val rawDisplayName = queryDisplayName(uri) ?: "shared_${System.currentTimeMillis()}"
                val resolverMime = runCatching { contentResolver.getType(uri) }.getOrNull()
                val effectiveMimeHint = if (
                    !resolverMime.isNullOrBlank() &&
                    resolverMime != "*/*" &&
                    resolverMime != "application/octet-stream"
                ) {
                    resolverMime
                } else if (!intentMimeHint.isNullOrBlank() && !intentMimeHint.contains("*")) {
                    intentMimeHint
                } else {
                    resolverMime
                }

                val sanitized = sanitizeName(rawDisplayName)
                var ext = sanitized.substringAfterLast('.', "").lowercase(Locale.ROOT)
                if (ext.isBlank()) {
                    ext = extensionForMime(effectiveMimeHint)
                }

                val tempPart = File(batchDir, ".stage_${System.nanoTime()}.part")
                val digest = MessageDigest.getInstance("SHA-256")
                var totalBytes = 0L
                val headerSample = ByteArray(16)
                var headerLen = 0

                openSourceStream(uri).use { input ->
                    tempPart.outputStream().use { output ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            val read = input.read(buffer)
                            if (read <= 0) break
                            if (headerLen < headerSample.size) {
                                val toCopy = minOf(read, headerSample.size - headerLen)
                                System.arraycopy(buffer, 0, headerSample, headerLen, toCopy)
                                headerLen += toCopy
                            }
                            output.write(buffer, 0, read)
                            digest.update(buffer, 0, read)
                            totalBytes += read
                        }
                        output.flush()
                    }
                }

                if (totalBytes <= 0L) {
                    tempPart.delete()
                    throw IllegalStateException("Shared file '$sanitized' is empty (0 bytes)")
                }

                // Magic-byte fallback when sending app provides no extension and generic MIME
                if (ext.isBlank() && headerLen >= 4) {
                    ext = sniffExtensionFromMagic(headerSample, headerLen)
                }
                if (ext.isBlank()) {
                    ext = "bin"
                }
                if (ext !in supportedExtensions && ext != "bin") {
                    tempPart.delete()
                    throw IllegalArgumentException("Unsupported shared file format: .$ext")
                }

                val finalOriginalName = if (sanitized.contains('.')) {
                    sanitized
                } else {
                    "$sanitized.$ext"
                }
                val uniqueStagedName = uniqueName(batchDir, finalOriginalName)
                val stagedFile = File(batchDir, uniqueStagedName)
                if (!tempPart.renameTo(stagedFile)) {
                    tempPart.copyTo(stagedFile, overwrite = true)
                    tempPart.delete()
                }

                val resolvedMime = if (
                    !effectiveMimeHint.isNullOrBlank() &&
                    effectiveMimeHint != "application/octet-stream" &&
                    !effectiveMimeHint.contains("*")
                ) {
                    effectiveMimeHint
                } else {
                    mimeFor(ext)
                }
                val shaHex = digest.digest().joinToString("") { "%02x".format(it) }
                newlyStaged += mapOf(
                    "id" to UUID.randomUUID().toString(),
                    "batchId" to batchId,
                    "originalName" to finalOriginalName,
                    "stagedPath" to stagedFile.absolutePath,
                    "mimeType" to resolvedMime,
                    "extension" to ext.uppercase(Locale.ROOT),
                    "category" to categoryFor(ext),
                    "sizeBytes" to totalBytes,
                    "sha256" to shaHex,
                    "receivedAtMs" to System.currentTimeMillis(),
                )
            } catch (error: Exception) {
                Log.e("PrivateVault.Share", "Failed staging shared URI $uri", error)
                errors += (error.message ?: "Could not access shared file")
            }
        }

        synchronized(shareStagingLock) {
            val current = readPendingJsonArrayLocked()
            // Deduplicate inside pending queue by sha256 + originalName
            val existingKeys = HashSet<String>()
            for (i in 0 until current.length()) {
                val obj = current.optJSONObject(i) ?: continue
                existingKeys += "${obj.optString("sha256")}:${obj.optString("originalName")}"
            }
            for (item in newlyStaged) {
                val key = "${item["sha256"]}:${item["originalName"]}"
                if (existingKeys.add(key)) {
                    current.put(JSONObject(item))
                } else {
                    // Clean duplicate staged temp copy
                    (item["stagedPath"] as? String)?.let { File(it).delete() }
                }
            }
            writePendingJsonArrayLocked(current)
        }

        return mapOf(
            "files" to readPendingSharedManifest(),
            "errors" to errors,
        )
    }

    private fun sniffExtensionFromMagic(header: ByteArray, len: Int): String {
        if (len >= 4 &&
            header[0] == 0x25.toByte() &&
            header[1] == 0x50.toByte() &&
            header[2] == 0x44.toByte() &&
            header[3] == 0x46.toByte()
        ) {
            return "pdf"
        }
        if (len >= 3 &&
            header[0] == 0xFF.toByte() &&
            header[1] == 0xD8.toByte() &&
            header[2] == 0xFF.toByte()
        ) {
            return "jpg"
        }
        if (len >= 4 &&
            header[0] == 0x89.toByte() &&
            header[1] == 0x50.toByte() &&
            header[2] == 0x4E.toByte() &&
            header[3] == 0x47.toByte()
        ) {
            return "png"
        }
        if (len >= 12 &&
            header[0] == 0x52.toByte() &&
            header[1] == 0x49.toByte() &&
            header[2] == 0x46.toByte() &&
            header[3] == 0x46.toByte() &&
            header[8] == 0x57.toByte() &&
            header[9] == 0x45.toByte() &&
            header[10] == 0x42.toByte() &&
            header[11] == 0x50.toByte()
        ) {
            return "webp"
        }
        return "txt"
    }

    private fun readPendingJsonArrayLocked(): JSONArray {
        val f = pendingManifestFile()
        if (!f.exists()) return JSONArray()
        return runCatching { JSONArray(f.readText()) }.getOrDefault(JSONArray())
    }

    private fun writePendingJsonArrayLocked(array: JSONArray) {
        val f = pendingManifestFile()
        f.parentFile?.mkdirs()
        f.writeText(array.toString())
    }

    private fun readPendingSharedManifest(): List<Map<String, Any>> {
        synchronized(shareStagingLock) {
            val arr = readPendingJsonArrayLocked()
            val validArray = JSONArray()
            val list = mutableListOf<Map<String, Any>>()
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                val path = obj.optString("stagedPath")
                val file = File(path)
                if (!file.exists() || file.length() <= 0L) continue
                validArray.put(obj)
                list += mapOf(
                    "id" to obj.optString("id"),
                    "batchId" to obj.optString("batchId"),
                    "originalName" to obj.optString("originalName"),
                    "stagedPath" to path,
                    "mimeType" to obj.optString("mimeType", "application/octet-stream"),
                    "extension" to obj.optString("extension", "FILE"),
                    "category" to obj.optString("category", "Other"),
                    "sizeBytes" to obj.optLong("sizeBytes", file.length()),
                    "sha256" to obj.optString("sha256"),
                    "receivedAtMs" to obj.optLong("receivedAtMs", System.currentTimeMillis()),
                )
            }
            if (validArray.length() != arr.length()) {
                writePendingJsonArrayLocked(validArray)
            }
            return list
        }
    }

    private fun removeStagedItems(ids: Set<String>, deleteFiles: Boolean) {
        synchronized(shareStagingLock) {
            val arr = readPendingJsonArrayLocked()
            val kept = JSONArray()
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                val id = obj.optString("id")
                if (ids.contains(id)) {
                    if (deleteFiles) {
                        val f = File(obj.optString("stagedPath"))
                        runCatching { f.delete() }
                        runCatching {
                            val parent = f.parentFile
                            if (parent != null && parent != sharedStagingRoot() && parent.listFiles().isNullOrEmpty()) {
                                parent.delete()
                            }
                        }
                    }
                } else {
                    kept.put(obj)
                }
            }
            writePendingJsonArrayLocked(kept)
        }
    }

    private fun clearAllStagedItems(deleteFiles: Boolean) {
        synchronized(shareStagingLock) {
            val arr = readPendingJsonArrayLocked()
            if (deleteFiles) {
                for (i in 0 until arr.length()) {
                    val obj = arr.optJSONObject(i) ?: continue
                    runCatching { File(obj.optString("stagedPath")).delete() }
                }
                runCatching {
                    sharedStagingRoot().listFiles()?.forEach { child ->
                        if (child.isDirectory) child.deleteRecursively()
                    }
                }
            }
            writePendingJsonArrayLocked(JSONArray())
        }
    }

    private fun buildStoragePermissionMap(): Map<String, Any> {
        val mediaImages = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.READ_MEDIA_IMAGES,
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
        val legacyStorage = if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.S_V2) {
            ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.READ_EXTERNAL_STORAGE,
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
        val allFiles = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            legacyStorage
        }
        return mapOf(
            "sdkInt" to Build.VERSION.SDK_INT,
            "mediaImagesGranted" to mediaImages,
            "legacyStorageGranted" to legacyStorage,
            "allFilesGranted" to allFiles,
        )
    }

    private fun sanitizeScope(raw: String?): String {
        val cleaned = raw?.replace(Regex("[^a-zA-Z0-9_-]"), "")?.trim().orEmpty()
        return cleaned.ifBlank { "u_0" }
    }

    private fun resolvePhoneFolderName(
        relativePath: String?,
        bucketName: String?,
        displayName: String,
        ext: String,
    ): String {
        val rel = (relativePath ?: "").replace('\\', '/').lowercase(Locale.ROOT)
        val bucketRaw = (bucketName ?: "").trim()
        val bucketLower = bucketRaw.lowercase(Locale.ROOT)
        val nameLower = displayName.lowercase(Locale.ROOT)
        val isImg = categoryFor(ext) == "Images"

        // 1. Screenshots & Screen Recordings
        if (rel.contains("screenshot") ||
            bucketLower.contains("screenshot") ||
            nameLower.startsWith("screenshot_") ||
            nameLower.startsWith("screenshot-") ||
            nameLower.contains("screen_shot")
        ) {
            return "Screenshots"
        }

        // 2. WhatsApp Images & WhatsApp Documents
        if (rel.contains("whatsapp") ||
            bucketLower.contains("whatsapp") ||
            Regex("^(img|doc|vid|aud|ptt|stk)-\\d{8}-wa.*", RegexOption.IGNORE_CASE).matches(displayName)
        ) {
            return "WhatsApp"
        }

        // 3. Camera Photos (DCIM/Camera, 100ANDRO, 100MEDIA, etc.)
        if (bucketLower == "camera" ||
            bucketLower == "100andro" ||
            bucketLower == "100media" ||
            bucketLower == "cameraroll" ||
            rel.contains("dcim/camera") ||
            (bucketLower == "dcim" && isImg)
        ) {
            return "Camera Photos"
        }

        // 4. Downloads
        if (bucketLower == "download" ||
            bucketLower == "downloads" ||
            rel.startsWith("download/") ||
            rel.startsWith("downloads/") ||
            rel.contains("/download/") ||
            rel.contains("/downloads/")
        ) {
            return "Downloads"
        }

        // 5. Common social & scanner folders
        if (rel.contains("telegram") || bucketLower.contains("telegram")) return "Telegram"
        if (rel.contains("instagram") || bucketLower.contains("instagram")) return "Instagram"
        if (rel.contains("snapchat") || bucketLower.contains("snapchat")) return "Snapchat"
        if (rel.contains("facebook") || bucketLower.contains("facebook") || nameLower.startsWith("fb_img")) {
            return "Facebook"
        }
        if (rel.contains("canva") || bucketLower.contains("canva")) return "Canva"
        if (rel.contains("camscanner") || bucketLower.contains("camscanner")) return "CamScanner"

        // 6. Preserve any real phone album / folder name from BUCKET_DISPLAY_NAME or parent folder
        val genericRoots = setOf(
            "", "0", "emulated", "sdcard", "storage", "external_primary",
            "primary", "files", "media", "trackpro",
        )
        if (bucketLower !in genericRoots) {
            if (bucketLower == "documents" && ext == "pdf") {
                return "PDFs"
            }
            return bucketRaw
        }

        // 7. Extract last directory segment from relativePath if available
        val segments = (relativePath ?: "")
            .replace('\\', '/')
            .split('/')
            .map { it.trim() }
            .filter { it.isNotEmpty() && it.lowercase(Locale.ROOT) !in genericRoots }
        val parentSeg = segments.lastOrNull()
        if (!parentSeg.isNullOrBlank()) {
            if (parentSeg.equals("Documents", ignoreCase = true) && ext == "pdf") return "PDFs"
            if (parentSeg.equals("Download", ignoreCase = true)) return "Downloads"
            if (parentSeg.equals("Camera", ignoreCase = true)) return "Camera Photos"
            return parentSeg
        }

        // 8. Clean fallback by file type
        return when {
            ext == "pdf" -> "PDFs"
            isImg -> "Camera Photos"
            else -> "Documents"
        }
    }

    private fun querySourceFolderForUri(uri: Uri, displayName: String, ext: String): String {
        var bucket: String? = null
        var relPath: String? = null
        runCatching {
            val cols = mutableListOf(MediaStore.MediaColumns.BUCKET_DISPLAY_NAME)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                cols += MediaStore.MediaColumns.RELATIVE_PATH
            }
            contentResolver.query(uri, cols.toTypedArray(), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val bIdx = c.getColumnIndex(MediaStore.MediaColumns.BUCKET_DISPLAY_NAME)
                    if (bIdx >= 0) bucket = c.getString(bIdx)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        val rIdx = c.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH)
                        if (rIdx >= 0) relPath = c.getString(rIdx)
                    }
                }
            }
        }
        if (relPath.isNullOrBlank()) {
            val decoded = runCatching { Uri.decode(uri.toString()) }.getOrDefault(uri.toString())
            val afterColon = decoded.substringAfterLast(':', "")
            if (afterColon.contains('/')) {
                relPath = afterColon.substringBeforeLast('/')
                if (bucket.isNullOrBlank()) {
                    bucket = relPath?.substringAfterLast('/')
                }
            }
        }
        return resolvePhoneFolderName(
            relativePath = relPath,
            bucketName = bucket,
            displayName = displayName,
            ext = ext,
        )
    }

    private fun scanDeviceStorageForDocuments(userScope: String): List<Map<String, Any>> {
        val appFlutterDir = applicationContext.getDir("flutter", MODE_PRIVATE)
        val indexFile = File(appFlutterDir, "vault_files/$userScope/.autoscan_index.json")
        val seenIndex = runCatching {
            if (indexFile.exists()) JSONObject(indexFile.readText()) else JSONObject()
        }.getOrDefault(JSONObject())

        val results = mutableListOf<Map<String, Any>>()
        val maxAutoScanFileBytes = 40L * 1024L * 1024L
        val maxPerScanBatch = 300

        fun processCandidate(
            sourceId: String,
            displayName: String,
            sizeBytes: Long,
            modifiedMs: Long,
            mimeHint: String?,
            relativePathHint: String?,
            bucketNameHint: String?,
            opener: () -> InputStream?,
        ) {
            if (results.size >= maxPerScanBatch) return
            if (sizeBytes <= 0L || sizeBytes > maxAutoScanFileBytes) return
            // Skip PrivateVault's own exported Downloads/TrackPro folder
            val normRel = (relativePathHint ?: "").replace('\\', '/').lowercase(Locale.ROOT)
            if (normRel.contains("download/trackpro") || normRel.contains("downloads/trackpro")) {
                return
            }

            val sanitized = sanitizeName(displayName)
            val ext = sanitized.substringAfterLast('.', "").lowercase(Locale.ROOT)
                .ifBlank { extensionForMime(mimeHint) }
            if (ext !in autoScanExtensions) return

            val sourceFolder = resolvePhoneFolderName(
                relativePath = relativePathHint,
                bucketName = bucketNameHint,
                displayName = sanitized,
                ext = ext,
            )

            val fingerprint = "$sizeBytes:$modifiedMs"
            if (seenIndex.optString(sourceId) == fingerprint) {
                val existingRel = seenIndex.optString("$sourceId#rel")
                if (existingRel.isNotBlank() && File(appFlutterDir, existingRel).exists()) {
                    seenIndex.put("$sourceId#folder", sourceFolder)
                    results += mapOf(
                        "sourceUri" to sourceId,
                        "originalName" to sanitized,
                        "storedName" to existingRel.substringAfterLast('/'),
                        "relativePath" to existingRel,
                        "mimeType" to mimeFor(ext),
                        "sizeBytes" to sizeBytes,
                        "category" to categoryFor(ext),
                        "sourceFolder" to sourceFolder,
                        "modifiedMs" to modifiedMs,
                    )
                    return
                }
            }

            val category = categoryFor(ext)
            val targetDir = File(appFlutterDir, "vault_files/$userScope/$category")
            if (!targetDir.exists() && !targetDir.mkdirs()) return
            val safeName = if (sanitized.contains('.')) sanitized else "$sanitized.$ext"
            val storedName = uniqueName(targetDir, safeName)
            val dest = File(targetDir, storedName)
            var copied = 0L
            val ok = runCatching {
                val stream = opener() ?: return@runCatching false
                stream.use { input ->
                    dest.outputStream().use { out ->
                        val buf = ByteArray(DEFAULT_BUFFER_SIZE)
                        while (true) {
                            val n = input.read(buf)
                            if (n <= 0) break
                            out.write(buf, 0, n)
                            copied += n
                        }
                        out.flush()
                    }
                }
                copied > 0L && dest.exists()
            }.getOrDefault(false)

            if (!ok) {
                dest.delete()
                return
            }

            val relPath = "vault_files/$userScope/$category/$storedName"
            seenIndex.put(sourceId, fingerprint)
            seenIndex.put("$sourceId#rel", relPath)
            seenIndex.put("$sourceId#folder", sourceFolder)
            results += mapOf(
                "sourceUri" to sourceId,
                "originalName" to safeName,
                "storedName" to storedName,
                "relativePath" to relPath,
                "mimeType" to mimeFor(ext),
                "sizeBytes" to copied,
                "category" to category,
                "sourceFolder" to sourceFolder,
                "modifiedMs" to if (modifiedMs > 0L) modifiedMs else System.currentTimeMillis(),
            )
        }

        val collections = mutableListOf<Uri>(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
            MediaStore.Files.getContentUri("external"),
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            collections.add(0, MediaStore.Downloads.EXTERNAL_CONTENT_URI)
        }

        val projectionList = mutableListOf(
            MediaStore.MediaColumns._ID,
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.SIZE,
            MediaStore.MediaColumns.DATE_MODIFIED,
            MediaStore.MediaColumns.MIME_TYPE,
            MediaStore.MediaColumns.BUCKET_DISPLAY_NAME,
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            projectionList += MediaStore.MediaColumns.RELATIVE_PATH
        } else {
            @Suppress("DEPRECATION")
            projectionList += MediaStore.MediaColumns.DATA
        }
        val projection = projectionList.toTypedArray()

        for (collection in collections) {
            if (results.size >= maxPerScanBatch) break
            runCatching {
                contentResolver.query(
                    collection,
                    projection,
                    null,
                    null,
                    "${MediaStore.MediaColumns.DATE_MODIFIED} DESC",
                )?.use { cursor ->
                    val idCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns._ID)
                    val nameCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.DISPLAY_NAME)
                    val sizeCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.SIZE)
                    val modCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.DATE_MODIFIED)
                    val mimeCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.MIME_TYPE)
                    val bucketCol = cursor.getColumnIndex(MediaStore.MediaColumns.BUCKET_DISPLAY_NAME)
                    val relCol = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        cursor.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH)
                    } else {
                        @Suppress("DEPRECATION")
                        cursor.getColumnIndex(MediaStore.MediaColumns.DATA)
                    }
                    while (cursor.moveToNext() && results.size < maxPerScanBatch) {
                        val id = cursor.getLong(idCol)
                        val name = cursor.getString(nameCol) ?: continue
                        val size = cursor.getLong(sizeCol)
                        val modSec = cursor.getLong(modCol)
                        val mime = cursor.getString(mimeCol)
                        val bucket = if (bucketCol >= 0) cursor.getString(bucketCol) else null
                        val rawRel = if (relCol >= 0) cursor.getString(relCol) else null
                        val relHint = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            rawRel
                        } else {
                            rawRel?.let { File(it).parentFile?.absolutePath }
                        }
                        val itemUri = ContentUris.withAppendedId(collection, id)
                        processCandidate(
                            sourceId = itemUri.toString(),
                            displayName = name,
                            sizeBytes = size,
                            modifiedMs = if (modSec > 0) modSec * 1000L else System.currentTimeMillis(),
                            mimeHint = mime,
                            relativePathHint = relHint,
                            bucketNameHint = bucket ?: relHint?.let { File(it).name },
                            opener = { runCatching { openSourceStream(itemUri) }.getOrNull() },
                        )
                    }
                }
            }
        }

        val extRoot = Environment.getExternalStorageDirectory()
        val publicDirs = listOfNotNull(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS),
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DCIM),
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES),
            extRoot?.let { File(it, "Android/media/com.whatsapp/WhatsApp/Media") },
            extRoot?.let { File(it, "WhatsApp/Media") },
        )
        for (pubDir in publicDirs) {
            if (results.size >= maxPerScanBatch) break
            runCatching {
                if (pubDir.exists() && pubDir.canRead()) {
                    pubDir.walkTopDown().maxDepth(4).forEach { file ->
                        if (file.isFile &&
                            !file.name.startsWith(".") &&
                            file.canRead() &&
                            results.size < maxPerScanBatch
                        ) {
                            val relFromRoot = extRoot?.let { root ->
                                file.parentFile?.absolutePath
                                    ?.removePrefix(root.absolutePath)
                                    ?.trimStart('/', '\\')
                            } ?: file.parentFile?.name
                            processCandidate(
                                sourceId = "file://${file.absolutePath}",
                                displayName = file.name,
                                sizeBytes = file.length(),
                                modifiedMs = file.lastModified(),
                                mimeHint = null,
                                relativePathHint = relFromRoot,
                                bucketNameHint = file.parentFile?.name,
                                opener = { runCatching { file.inputStream() }.getOrNull() },
                            )
                        }
                    }
                }
            }
        }

        runCatching {
            indexFile.parentFile?.mkdirs()
            indexFile.writeText(seenIndex.toString())
        }
        return results
    }

    private fun queryGalleryAlbums(): List<Map<String, Any>> {
        val counts = LinkedHashMap<String, Int>()
        val cols = mutableListOf(
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.BUCKET_DISPLAY_NAME,
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            cols += MediaStore.MediaColumns.RELATIVE_PATH
        } else {
            @Suppress("DEPRECATION")
            cols += MediaStore.MediaColumns.DATA
        }
        runCatching {
            contentResolver.query(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                cols.toTypedArray(),
                null,
                null,
                "${MediaStore.MediaColumns.DATE_MODIFIED} DESC",
            )?.use { cursor ->
                val nameCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.DISPLAY_NAME)
                val bucketCol = cursor.getColumnIndex(MediaStore.MediaColumns.BUCKET_DISPLAY_NAME)
                val relCol = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    cursor.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH)
                } else {
                    @Suppress("DEPRECATION")
                    cursor.getColumnIndex(MediaStore.MediaColumns.DATA)
                }
                while (cursor.moveToNext()) {
                    val name = cursor.getString(nameCol) ?: continue
                    val bucket = if (bucketCol >= 0) cursor.getString(bucketCol) else null
                    val rawRel = if (relCol >= 0) cursor.getString(relCol) else null
                    val relHint = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        rawRel
                    } else {
                        rawRel?.let { File(it).parentFile?.absolutePath }
                    }
                    val normRel = (relHint ?: "").replace('\\', '/').lowercase(Locale.ROOT)
                    if (normRel.contains("download/trackpro") || normRel.contains("downloads/trackpro")) {
                        continue
                    }
                    val ext = name.substringAfterLast('.', "").lowercase(Locale.ROOT)
                    val album = resolvePhoneFolderName(
                        relativePath = relHint,
                        bucketName = bucket,
                        displayName = name,
                        ext = ext.ifBlank { "jpg" },
                    )
                    counts[album] = (counts[album] ?: 0) + 1
                }
            }
        }
        return counts.entries
            .sortedByDescending { it.value }
            .map { mapOf("albumName" to it.key, "count" to it.value) }
    }

    private fun saveVaultFileToDownloads(
        sourcePath: String,
        displayName: String,
        mimeType: String,
        docId: Int?,
    ): String {
        val src = File(sourcePath)
        if (!src.exists()) {
            throw IllegalStateException("Source document not found")
        }
        val cleanName = sanitizeName(displayName)
        val totalBytes = src.length().coerceAtLeast(1L)
        val notifId = 7100 + (cleanName.hashCode() and 0x7FF)
        val navTarget = if (mimeType.startsWith("image/")) "images" else "documents"

        AppNotificationHelper.showProgressNotification(
            context = this,
            notificationId = notifId,
            category = "download",
            title = "Downloading File",
            description = "Saving to Downloads/TrackPro...",
            fileName = cleanName,
            status = "0%",
            progress = 0,
            maxProgress = 100,
            indeterminate = false,
            navTarget = navTarget,
        )

        val savedLabel: String
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, cleanName)
                put(MediaStore.Downloads.MIME_TYPE, mimeType)
                put(
                    MediaStore.Downloads.RELATIVE_PATH,
                    "${Environment.DIRECTORY_DOWNLOADS}/TrackPro",
                )
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("Could not create entry in Downloads")
            try {
                contentResolver.openOutputStream(uri)?.use { output ->
                    src.inputStream().use { input ->
                        val buffer = ByteArray(32 * 1024)
                        var copied = 0L
                        var lastPct = -1
                        while (true) {
                            val read = input.read(buffer)
                            if (read <= 0) break
                            output.write(buffer, 0, read)
                            copied += read
                            val pct = ((copied * 100L) / totalBytes).toInt().coerceIn(0, 100)
                            if (pct >= lastPct + 15 || pct == 100) {
                                lastPct = pct
                                AppNotificationHelper.showProgressNotification(
                                    context = this,
                                    notificationId = notifId,
                                    category = "download",
                                    title = "Downloading File",
                                    description = "Saving to Downloads/TrackPro...",
                                    fileName = cleanName,
                                    status = "Downloading ($pct%)",
                                    progress = pct,
                                    maxProgress = 100,
                                    indeterminate = false,
                                    navTarget = navTarget,
                                )
                            }
                        }
                        output.flush()
                    }
                } ?: throw IllegalStateException("Could not open Downloads output stream")
                val doneValues = ContentValues().apply {
                    put(MediaStore.Downloads.IS_PENDING, 0)
                }
                contentResolver.update(uri, doneValues, null, null)
            } catch (e: Exception) {
                contentResolver.delete(uri, null, null)
                throw e
            }
            savedLabel = "Downloads/TrackPro/$cleanName"
        } else {
            val dir = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                "TrackPro",
            )
            dir.mkdirs()
            val out = File(dir, uniqueName(dir, cleanName))
            src.copyTo(out, overwrite = false)
            savedLabel = "Downloads/TrackPro/${out.name}"
        }

        AppNotificationHelper.showStatusNotification(
            context = this,
            notificationId = notifId,
            category = "download",
            title = "Download Complete",
            description = "Saved to $savedLabel",
            fileName = cleanName,
            status = "Completed",
            navTarget = if (docId != null && docId > 0) "document:$docId" else navTarget,
            docId = docId,
        )
        return savedLabel
    }

    private fun extractOfficeXmlText(file: File): String? {
        if (!file.exists()) return null
        val lower = file.name.lowercase(Locale.ROOT)
        val targetEntry = when {
            lower.endsWith(".docx") -> "word/document.xml"
            lower.endsWith(".odt") -> "content.xml"
            else -> return null
        }
        ZipInputStream(file.inputStream()).use { zis ->
            while (true) {
                val entry = zis.nextEntry ?: break
                if (entry.name == targetEntry) {
                    val parser = Xml.newPullParser()
                    parser.setInput(zis, "UTF-8")
                    val sb = StringBuilder()
                    var event = parser.eventType
                    while (event != XmlPullParser.END_DOCUMENT) {
                        if (event == XmlPullParser.TEXT) {
                            val t = parser.text
                            if (!t.isNullOrEmpty()) sb.append(t)
                        } else if (event == XmlPullParser.END_TAG) {
                            val tag = parser.name ?: ""
                            if (tag == "p" || tag.endsWith(":p") || tag == "br" || tag.endsWith(":line-break")) {
                                sb.append('\n')
                            } else if (tag == "tab" || tag.endsWith(":tab")) {
                                sb.append('\t')
                            }
                        }
                        event = parser.next()
                    }
                    return sb.toString().replace(Regex("\n{3,}"), "\n\n").trim()
                }
            }
        }
        return null
    }

    private fun computeDeviceAndAppStorageStats(): Map<String, Long> {
        val stat = StatFs(Environment.getDataDirectory().path)
        val total = stat.blockCountLong * stat.blockSizeLong
        val avail = stat.availableBlocksLong * stat.blockSizeLong
        val dataRoot = File(applicationInfo.dataDir)
        val appTotal = directorySize(dataRoot)
        val cacheTotal = directorySize(cacheDir) + directorySize(codeCacheDir)
        return mapOf(
            "deviceTotalBytes" to total,
            "deviceAvailableBytes" to avail,
            "appTotalBytes" to appTotal,
            "cacheBytes" to cacheTotal,
        )
    }

    private fun directorySize(dir: File?): Long {
        if (dir == null || !dir.exists()) return 0L
        var sum = 0L
        dir.walkTopDown().forEach { f ->
            if (f.isFile) sum += f.length()
        }
        return sum
    }

    private fun queryLaunchableApps(): List<Map<String, Any?>> {
        val pm = packageManager
        val mainIntent = Intent(Intent.ACTION_MAIN, null).apply {
            addCategory(Intent.CATEGORY_LAUNCHER)
        }
        val activities = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.queryIntentActivities(mainIntent, PackageManager.ResolveInfoFlags.of(0L))
        } else {
            @Suppress("DEPRECATION")
            pm.queryIntentActivities(mainIntent, 0)
        }
        val seenPackages = HashSet<String>()
        val list = mutableListOf<Map<String, Any?>>()
        for (ri in activities) {
            val pkg = ri.activityInfo?.packageName ?: continue
            if (pkg == packageName || !seenPackages.add(pkg)) continue
            val appInfo = ri.activityInfo.applicationInfo
            val label = ri.loadLabel(pm)?.toString()?.trim().orEmpty().ifBlank { pkg }
            val isSystem = (appInfo.flags and ApplicationInfo.FLAG_SYSTEM) != 0 &&
                (appInfo.flags and ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) == 0
            val iconBytes = runCatching { drawableToPng(ri.loadIcon(pm), 72) }.getOrNull()
            list += mapOf(
                "packageName" to pkg,
                "appName" to label,
                "isSystemApp" to isSystem,
                "iconBytes" to iconBytes,
            )
        }
        list.sortBy { (it["appName"] as? String)?.lowercase(Locale.ROOT) ?: "" }
        return list
    }

    private fun drawableToPng(drawable: Drawable, sizePx: Int): ByteArray {
        val bmp = if (drawable is BitmapDrawable && drawable.bitmap != null) {
            Bitmap.createScaledBitmap(drawable.bitmap, sizePx, sizePx, true)
        } else {
            val bitmap = Bitmap.createBitmap(sizePx, sizePx, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            drawable.setBounds(0, 0, canvas.width, canvas.height)
            drawable.draw(canvas)
            bitmap
        }
        val out = ByteArrayOutputStream()
        bmp.compress(Bitmap.CompressFormat.PNG, 90, out)
        return out.toByteArray()
    }

    private fun importUris(uris: List<Uri>, mode: String?): Map<String, Any> {
        val files = mutableListOf<Map<String, Any>>()
        val errors = mutableListOf<String>()
        for (uri in uris) {
            try {
                files += copyUriToPrivateStorage(uri, mode)
            } catch (error: Exception) {
                val message = error.message ?: "Could not read selected file"
                Log.e("PrivateVault.FileImport", "Import failed: $message", error)
                errors += message
            }
        }
        return mapOf("cancelled" to false, "files" to files, "errors" to errors)
    }

    private fun copyUriToPrivateStorage(uri: Uri, modeAndScope: String?): Map<String, Any> {
        val parts = (modeAndScope ?: "doc|u_0").split("|")
        val mode = parts.firstOrNull()?.takeIf { it != "doc" }
        val userScope = sanitizeScope(parts.getOrNull(1))
        val originalName = queryDisplayName(uri) ?: "import_${System.currentTimeMillis()}"
        val sourceMime = contentResolver.getType(uri)
        val sanitizedName = sanitizeName(originalName)
        val detectedExtension = sanitizedName.substringAfterLast('.', "")
            .lowercase(Locale.ROOT)
        val extension = if (detectedExtension.isBlank()) {
            extensionForMime(sourceMime)
        } else {
            detectedExtension
        }
        val safeName = if (detectedExtension.isBlank() && extension.isNotBlank()) {
            "$sanitizedName.$extension"
        } else {
            sanitizedName
        }
        if (extension !in supportedExtensions) {
            throw IllegalArgumentException("Unsupported file type: $safeName")
        }
        if (mode == "backup" && extension != "pvault") {
            throw IllegalArgumentException("Only .pvault backup files can be restored")
        }
        if (mode == "csv" && extension != "csv") {
            throw IllegalArgumentException("Please select a .csv Google Passwords file")
        }
        val category = if (mode == "backup") "Backup" else categoryFor(extension)
        val appFlutterDir = applicationContext.getDir("flutter", MODE_PRIVATE)
        val relativeDir = if (mode == "backup") {
            "vault_files/Backup"
        } else {
            "vault_files/$userScope/$category"
        }
        val directory = File(appFlutterDir, relativeDir)
        if (!directory.exists() && !directory.mkdirs()) {
            throw IllegalStateException("Could not create private storage directory")
        }
        val storedName = uniqueName(directory, safeName)
        val destination = File(directory, storedName)
        val temporary = File(directory, ".${storedName}.${System.nanoTime()}.part")
        var copiedBytes = 0L
        try {
            val input = openSourceStream(uri)
            input.use { source ->
                temporary.outputStream().use { output ->
                    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                    while (true) {
                        val count = source.read(buffer)
                        if (count <= 0) break
                        output.write(buffer, 0, count)
                        copiedBytes += count
                    }
                    output.flush()
                }
            }
            if (copiedBytes <= 0L || !temporary.exists()) {
                throw IllegalStateException("The selected file is empty or incomplete")
            }
            if (!temporary.renameTo(destination)) {
                temporary.copyTo(destination, overwrite = false)
                temporary.delete()
            }
            if (!destination.exists() || destination.length() != copiedBytes) {
                throw IllegalStateException("The copied file failed verification")
            }
        } catch (error: Exception) {
            temporary.delete()
            throw IllegalStateException(
                "Could not import $safeName: ${error.message ?: "read or copy failure"}",
                error,
            )
        }
        if (destination.length() <= 0L) {
            destination.delete()
            throw IllegalStateException("Could not import $safeName: the copied file is empty")
        }
        val mimeType = if (
            sourceMime.isNullOrBlank() ||
            sourceMime == "application/octet-stream" ||
            sourceMime == "*/*"
        ) {
            mimeFor(extension)
        } else {
            sourceMime
        }
        val detectedFolder = if (mode == "backup") {
            ""
        } else {
            querySourceFolderForUri(uri, safeName, extension)
        }
        return mapOf(
            "originalName" to originalName,
            "storedName" to storedName,
            "relativePath" to "$relativeDir/$storedName",
            "mimeType" to mimeType,
            "sizeBytes" to copiedBytes,
            "category" to category,
            "sourceFolder" to detectedFolder,
        )
    }

    private fun openSourceStream(uri: Uri): InputStream {
        val failures = mutableListOf<Exception>()
        try {
            contentResolver.openInputStream(uri)?.let { return it }
        } catch (error: Exception) {
            failures += error
        }
        try {
            contentResolver.openFileDescriptor(uri, "r")?.let {
                return ParcelFileDescriptor.AutoCloseInputStream(it)
            }
        } catch (error: Exception) {
            failures += error
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && DocumentsContract.isDocumentUri(this, uri)) {
            try {
                val mediaUri = MediaStore.getMediaUri(this, uri)
                if (mediaUri != null) {
                    contentResolver.openInputStream(mediaUri)?.let { return it }
                }
            } catch (error: Exception) {
                failures += error
            }
        }
        val cause = failures.firstOrNull()
        throw IllegalStateException(
            "Android denied access to this file. Pick it from Downloads or Internal storage.",
            cause,
        )
    }

    private fun queryDisplayName(uri: Uri): String? {
        runCatching {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val name = cursor.getString(0)
                        if (!name.isNullOrBlank()) return name
                    }
                }
        }
        return uri.lastPathSegment?.substringAfterLast('/')
    }

    private fun sanitizeName(name: String): String {
        val cleaned = name.substringAfterLast('/').substringAfterLast('\\')
            .replace(Regex("[\\u0000-\\u001F]"), "_").trim()
        return if (cleaned.isBlank()) "import_${System.currentTimeMillis()}" else cleaned
    }

    private fun uniqueName(directory: File, originalName: String): String {
        val stem = originalName.substringBeforeLast('.', originalName)
        val extension = originalName.substringAfterLast('.', "").let { if (it.isEmpty()) "" else ".$it" }
        var candidate = originalName
        var index = 1
        while (File(directory, candidate).exists()) candidate = "${stem}_${index++}$extension"
        return candidate
    }

    private fun categoryFor(extension: String): String = when (extension) {
        "pdf" -> "PDF"
        "jpg", "jpeg", "png", "webp", "gif", "bmp", "heic", "heif" -> "Images"
        "doc", "docx", "odt", "rtf" -> "Word"
        "xls", "xlsx", "ods", "csv" -> "Excel"
        "ppt", "pptx", "odp" -> "PowerPoint"
        else -> "Other"
    }

    private fun mimeFor(extension: String): String = when (extension) {
        "pdf" -> "application/pdf"
        "jpg", "jpeg" -> "image/jpeg"
        "png" -> "image/png"
        "webp" -> "image/webp"
        "gif" -> "image/gif"
        "bmp" -> "image/bmp"
        "heic" -> "image/heic"
        "heif" -> "image/heif"
        "doc" -> "application/msword"
        "docx" -> "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        "odt" -> "application/vnd.oasis.opendocument.text"
        "rtf" -> "application/rtf"
        "xls" -> "application/vnd.ms-excel"
        "xlsx" -> "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        "ods" -> "application/vnd.oasis.opendocument.spreadsheet"
        "csv" -> "text/csv"
        "ppt" -> "application/vnd.ms-powerpoint"
        "pptx" -> "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        "odp" -> "application/vnd.oasis.opendocument.presentation"
        "txt" -> "text/plain"
        "md" -> "text/markdown"
        "json" -> "application/json"
        "zip" -> "application/zip"
        "pvault" -> "application/octet-stream"
        else -> "application/octet-stream"
    }

    private fun extensionForMime(mimeType: String?): String = when (mimeType) {
        "application/pdf" -> "pdf"
        "image/jpeg", "image/jpg" -> "jpg"
        "image/png" -> "png"
        "image/webp" -> "webp"
        "image/gif" -> "gif"
        "image/bmp" -> "bmp"
        "image/heic" -> "heic"
        "image/heif" -> "heif"
        "application/msword" -> "doc"
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document" -> "docx"
        "application/vnd.oasis.opendocument.text" -> "odt"
        "application/rtf", "text/rtf" -> "rtf"
        "application/vnd.ms-excel" -> "xls"
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" -> "xlsx"
        "application/vnd.oasis.opendocument.spreadsheet" -> "ods"
        "text/csv", "text/comma-separated-values" -> "csv"
        "application/vnd.ms-powerpoint" -> "ppt"
        "application/vnd.openxmlformats-officedocument.presentationml.presentation" -> "pptx"
        "application/vnd.oasis.opendocument.presentation" -> "odp"
        "text/plain" -> "txt"
        "text/markdown" -> "md"
        "application/json" -> "json"
        "application/zip", "application/x-zip-compressed" -> "zip"
        else -> ""
    }

    companion object {
        private val autoScanExtensions = setOf(
            "pdf", "doc", "docx", "odt", "rtf",
            "xls", "xlsx", "ods", "csv",
            "ppt", "pptx", "odp",
            "txt", "md",
            "jpg", "jpeg", "png", "webp", "gif", "bmp", "heic", "heif",
        )
        private val supportedExtensions = autoScanExtensions + setOf("json", "zip", "pvault")
        private val supportedMimeTypes = arrayOf(
            "application/pdf",
            "image/jpeg", "image/png", "image/webp", "image/gif", "image/bmp", "image/heic", "image/heif",
            "application/msword",
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            "application/vnd.oasis.opendocument.text",
            "application/rtf", "text/rtf",
            "application/vnd.ms-excel",
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            "application/vnd.oasis.opendocument.spreadsheet",
            "text/csv", "text/comma-separated-values",
            "application/vnd.ms-powerpoint",
            "application/vnd.openxmlformats-officedocument.presentationml.presentation",
            "application/vnd.oasis.opendocument.presentation",
            "text/plain", "text/markdown", "application/json",
            "application/zip", "application/x-zip-compressed",
            "application/octet-stream",
        )
    }
}

package com.example.track_pro

import android.net.Uri
import android.content.Intent
import android.provider.OpenableColumns
import android.os.Bundle
import android.util.Log
import android.view.WindowManager
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors

class MainActivity : FlutterFragmentActivity() {
    private val nativeImportChannel = "com.privatevault/native_file_import"
    private val importExecutor = Executors.newSingleThreadExecutor()
    private var pendingImportResult: MethodChannel.Result? = null
    private var pendingImportMode: String? = null

    private val documentPicker: ActivityResultLauncher<Intent> =
        registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { activityResult ->
            val result = pendingImportResult
            pendingImportResult = null
            val mode = pendingImportMode
            pendingImportMode = null
            if (result == null) return@registerForActivityResult
            if (activityResult.resultCode != RESULT_OK) {
                result.success(mapOf("cancelled" to true, "files" to emptyList<Any>(), "errors" to emptyList<String>()))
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
                result.success(mapOf("cancelled" to false, "files" to emptyList<Any>(), "errors" to listOf("No file was selected")))
                return@registerForActivityResult
            }
            importExecutor.execute {
                try {
                    val imported = importUris(uris, mode)
                    runOnUiThread { result.success(imported) }
                } catch (error: Exception) {
                    runOnUiThread {
                        result.error("import_failed", error.message ?: "Could not import selected files", null)
                    }
                }
            }
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.setFlags(
            WindowManager.LayoutParams.FLAG_SECURE,
            WindowManager.LayoutParams.FLAG_SECURE,
        )
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, nativeImportChannel)
            .setMethodCallHandler { call, result ->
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
                pendingImportMode = mode
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "*/*"
                    putExtra(Intent.EXTRA_ALLOW_MULTIPLE, allowMultiple)
                    putExtra(Intent.EXTRA_MIME_TYPES, supportedMimeTypes)
                }
                try {
                    documentPicker.launch(intent)
                } catch (error: Exception) {
                    pendingImportResult = null
                    pendingImportMode = null
                    result.error("picker_unavailable", error.message, null)
                }
            }
    }

    override fun onDestroy() {
        importExecutor.shutdownNow()
        super.onDestroy()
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

    private fun copyUriToPrivateStorage(uri: Uri, mode: String?): Map<String, Any> {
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
        Log.i(
            "PrivateVault.FileImport",
            "Reading provider=${uri.authority ?: "unknown"} name=$safeName " +
                "mime=${sourceMime ?: "unknown"}",
        )
        if (extension !in supportedExtensions) {
            throw IllegalArgumentException("Unsupported file type: $safeName")
        }
        if (mode == "backup" && extension != "pvault") {
            throw IllegalArgumentException("Only .pvault backup files can be restored")
        }
        val category = if (mode == "backup") "Backup" else categoryFor(extension)
        val directory = File(filesDir, "vault_files/$category")
        if (!directory.exists() && !directory.mkdirs()) {
            throw IllegalStateException("Could not create private storage directory")
        }
        val storedName = uniqueName(directory, safeName)
        val destination = File(directory, storedName)
        val temporary = File(directory, ".${storedName}.${System.nanoTime()}.part")
        var copiedBytes = 0L
        try {
            val input = contentResolver.openInputStream(uri)
                ?: throw IllegalStateException("The selected file cannot be opened")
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
        val mimeType = sourceMime ?: mimeFor(extension)
        Log.i(
            "PrivateVault.FileImport",
            "Imported name=$storedName bytes=$copiedBytes category=$category",
        )
        return mapOf(
            "originalName" to originalName,
            "storedName" to storedName,
            "relativePath" to "vault_files/$category/$storedName",
            "mimeType" to mimeType,
            "sizeBytes" to copiedBytes,
            "category" to category,
        )
    }

    private fun queryDisplayName(uri: Uri): String? {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) return cursor.getString(0)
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
        "jpg", "jpeg", "png", "webp" -> "Images"
        "doc", "docx" -> "Word"
        "xls", "xlsx" -> "Excel"
        "ppt", "pptx" -> "PowerPoint"
        else -> "Other"
    }

    private fun mimeFor(extension: String): String = when (extension) {
        "pdf" -> "application/pdf"
        "jpg", "jpeg" -> "image/jpeg"
        "png" -> "image/png"
        "webp" -> "image/webp"
        "doc" -> "application/msword"
        "docx" -> "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        "xls" -> "application/vnd.ms-excel"
        "xlsx" -> "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        "ppt" -> "application/vnd.ms-powerpoint"
        "pptx" -> "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        "txt" -> "text/plain"
        "zip" -> "application/zip"
        "pvault" -> "application/octet-stream"
        else -> "application/octet-stream"
    }

    private fun extensionForMime(mimeType: String?): String = when (mimeType) {
        "application/pdf" -> "pdf"
        "image/jpeg" -> "jpg"
        "image/png" -> "png"
        "image/webp" -> "webp"
        "application/msword" -> "doc"
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document" -> "docx"
        "application/vnd.ms-excel" -> "xls"
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" -> "xlsx"
        "application/vnd.ms-powerpoint" -> "ppt"
        "application/vnd.openxmlformats-officedocument.presentationml.presentation" -> "pptx"
        "text/plain" -> "txt"
        "application/zip" -> "zip"
        else -> ""
    }

    companion object {
        private val supportedExtensions = setOf(
            "pdf", "jpg", "jpeg", "png", "webp", "doc", "docx", "xls", "xlsx",
            "ppt", "pptx", "txt", "zip", "pvault",
        )
        private val supportedMimeTypes = arrayOf(
            "application/pdf", "image/jpeg", "image/png", "image/webp",
            "application/msword", "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            "application/vnd.ms-excel", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            "application/vnd.ms-powerpoint", "application/vnd.openxmlformats-officedocument.presentationml.presentation",
            "text/plain", "application/zip", "application/octet-stream",
        )
    }
}

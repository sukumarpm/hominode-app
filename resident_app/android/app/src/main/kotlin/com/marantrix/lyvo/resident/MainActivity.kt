package com.marantrix.hominode.resident

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.ContentValues
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.DocumentsContract
import android.net.Uri
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Optional Android UPI activity result. An intent result is NOT bank evidence:
 * returned status/reference fields are advisory and must be Admin-verified.
 */
class MainActivity : FlutterActivity() {
    private val upiChannel = "hominode/upi"
    private val filesChannel = "hominode/files"
    private val saveRequestCode = 7642
    private var pendingSaveResult: MethodChannel.Result? = null
    private var pendingSaveBytes: ByteArray? = null
    private var pendingSaveFilename: String? = null
    private val upiRequestCode = 7641
    private var pendingUpiResult: MethodChannel.Result? = null

    @Suppress("DEPRECATION")
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, filesChannel)
            .setMethodCallHandler { call, result ->
                if (call.method != "savePdfToDownloads") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val filename = call.argument<String>("filename")
                val bytes = call.argument<ByteArray>("bytes")
                if (filename.isNullOrBlank() || filename.contains('/') ||
                    filename.contains('\\') || bytes == null || bytes.isEmpty()) {
                    result.error("INVALID_ARGS", "Missing receipt file data.", null)
                    return@setMethodCallHandler
                }
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        result.success(savePdfToDownloads(filename, bytes))
                    } else {
                        // SAF avoids broad storage permissions on Android 9 and older.
                        if (pendingSaveResult != null) {
                            result.error("IN_PROGRESS", "A receipt save is already active.", null)
                            return@setMethodCallHandler
                        }
                        pendingSaveResult = result
                        pendingSaveBytes = bytes
                        pendingSaveFilename = filename
                        startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "application/pdf"
                            putExtra(Intent.EXTRA_TITLE, filename)
                        }, saveRequestCode)
                    }
                } catch (_: Exception) {
                    clearPendingSave()
                    result.error("SAVE_FAILED", "Receipt could not be saved.", null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, upiChannel)
            .setMethodCallHandler { call, result ->
                if (call.method != "launchPayment") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (pendingUpiResult != null) {
                    result.error("IN_PROGRESS", "A UPI handoff is already active.", null)
                    return@setMethodCallHandler
                }
                val paymentUri = call.argument<String>("uri")
                if (paymentUri.isNullOrBlank() ||
                    !paymentUri.startsWith("upi://pay?", ignoreCase = true)) {
                    result.error("INVALID_URI", "Invalid UPI payment intent.", null)
                    return@setMethodCallHandler
                }
                try {
                    val intent = Intent(Intent.ACTION_VIEW, Uri.parse(paymentUri))
                    pendingUpiResult = result
                    startActivityForResult(intent, upiRequestCode)
                } catch (_: ActivityNotFoundException) {
                    pendingUpiResult = null
                    result.error("NO_UPI_APP", "No compatible UPI application was found.", null)
                } catch (_: Exception) {
                    pendingUpiResult = null
                    result.error("UPI_LAUNCH_FAILED", "UPI application could not be opened.", null)
                }
            }
    }

    // Adapted from the existing short-reference Downloads implementation.
    @android.annotation.TargetApi(Build.VERSION_CODES.Q)
    private fun savePdfToDownloads(filename: String, bytes: ByteArray): String {
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, filename)
            put(MediaStore.Downloads.MIME_TYPE, "application/pdf")
            put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw IllegalStateException("Downloads unavailable")
        try {
            contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                ?: throw IllegalStateException("Downloads unavailable")
            val savedName = savedDisplayName(uri, filename)
            val published = ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }
            check(contentResolver.update(uri, published, null, null) == 1)
            return "Downloads/$savedName"
        } catch (error: Exception) {
            // Never leave a partial or empty download after a failed write.
            runCatching { contentResolver.delete(uri, null, null) }
            throw error
        }
    }

    private fun savedDisplayName(uri: Uri, fallback: String): String {
        return contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
            ?: fallback
    }

    private fun clearPendingSave() {
        pendingSaveResult = null
        pendingSaveBytes = null
        pendingSaveFilename = null
    }

    private fun finishDocumentSave(resultCode: Int, data: Intent?) {
        val result = pendingSaveResult ?: return
        val bytes = pendingSaveBytes
        val filename = pendingSaveFilename ?: "receipt.pdf"
        clearPendingSave()
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return
        }
        try {
            checkNotNull(bytes)
            contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                ?: throw IllegalStateException("Save location unavailable")
            result.success(savedDisplayName(uri, filename))
        } catch (_: Exception) {
            runCatching { DocumentsContract.deleteDocument(contentResolver, uri) }
            result.error("SAVE_FAILED", "Receipt could not be saved.", null)
        }
    }

    @Deprecated("Android activity result callback for optional UPI app responses")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == saveRequestCode) {
            finishDocumentSave(resultCode, data)
            return
        }
        if (requestCode != upiRequestCode) return
        val result = pendingUpiResult ?: return
        pendingUpiResult = null
        // Apps differ widely: some return 'response', some separate extras, some nothing.
        val response = data?.getStringExtra("response")
            ?: data?.getStringExtra("Response")
            ?: ""
        val status = data?.getStringExtra("Status") ?: data?.getStringExtra("status") ?: ""
        val reference = data?.getStringExtra("txnId")
            ?: data?.getStringExtra("ApprovalRefNo")
            ?: data?.getStringExtra("txnRef")
            ?: ""
        result.success(mapOf(
            "returnedToApp" to true,
            "androidResultOk" to (resultCode == Activity.RESULT_OK),
            "response" to response.take(2048),
            "status" to status.take(64),
            "reference" to reference.take(200),
        ))
    }

    override fun onDestroy() {
        pendingSaveResult?.error("SAVE_INTERRUPTED", "Receipt save was interrupted.", null)
        clearPendingSave()
        pendingUpiResult?.error("UPI_INTERRUPTED", "The UPI handoff was interrupted.", null)
        pendingUpiResult = null
        super.onDestroy()
    }
}

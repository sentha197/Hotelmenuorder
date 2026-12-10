package com.dineqr.admin

import android.content.ContentValues
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Bill PDFs saved to the public Downloads folder (PdfDownloads in
        // lib/services/pdf_downloads.dart). MediaStore needs no permission
        // from Android 10; older versions use the share sheet instead.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.dineqr.admin/downloads")
            .setMethodCallHandler { call, result ->
                if (call.method != "savePdf") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                    result.error("unsupported", "Saving to Downloads needs Android 10 or later.", null)
                    return@setMethodCallHandler
                }
                val name = call.argument<String>("name") ?: "bill.pdf"
                val bytes = call.argument<ByteArray>("bytes")
                if (bytes == null || bytes.isEmpty()) {
                    result.error("empty", "The PDF is empty.", null)
                    return@setMethodCallHandler
                }
                thread {
                    try {
                        val values = ContentValues().apply {
                            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                            put(MediaStore.MediaColumns.MIME_TYPE, "application/pdf")
                            put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                            put(MediaStore.MediaColumns.IS_PENDING, 1)
                        }
                        val resolver = applicationContext.contentResolver
                        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                            ?: throw IllegalStateException("Downloads is not available.")
                        try {
                            resolver.openOutputStream(uri)?.use { it.write(bytes) }
                                ?: throw IllegalStateException("Downloads is not available.")
                            values.clear()
                            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                            resolver.update(uri, values, null, null)
                        } catch (e: Exception) {
                            resolver.delete(uri, null, null)
                            throw e
                        }
                        runOnUiThread { result.success("Downloads") }
                    } catch (e: Exception) {
                        runOnUiThread { result.error("failed", e.message ?: "The PDF could not be saved.", null) }
                    }
                }
            }
    }
}

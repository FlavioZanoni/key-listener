package dev.flaggzz.key_listener

import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pendingUri: Uri? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        pendingUri = intentUri(intent)
        channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "key_listener/open_file"
        ).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "getInitialFile" -> {
                        val uri = pendingUri
                        pendingUri = null
                        if (uri == null) {
                            result.success(null)
                        } else {
                            // Content providers can be slow (cloud-backed
                            // files); never read them on the UI thread.
                            Thread {
                                val data = readFile(uri)
                                runOnUiThread { result.success(data) }
                            }.start()
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        intentUri(intent)?.let { uri ->
            Thread {
                val data = readFile(uri)
                if (data != null) {
                    runOnUiThread { channel?.invokeMethod("openFile", data) }
                }
            }.start()
        }
    }

    private fun intentUri(intent: Intent?): Uri? =
        if (intent?.action == Intent.ACTION_VIEW) intent.data else null

    private fun readFile(uri: Uri): Map<String, Any>? = try {
        val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
        if (bytes == null) null else mapOf("name" to displayName(uri), "bytes" to bytes)
    } catch (_: Exception) {
        null
    }

    private fun displayName(uri: Uri): String {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { c ->
                if (c.moveToFirst() && !c.isNull(0)) return c.getString(0)
            }
        return uri.lastPathSegment ?: "Untitled"
    }
}

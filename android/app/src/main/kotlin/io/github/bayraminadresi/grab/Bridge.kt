package io.github.bayraminadresi.grab

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Environment
import android.os.Handler
import android.os.Looper
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * The one channel between Dart and Android.
 *
 * Dart → Android: folders, progress notification (foreground service),
 * finished/failed notifications, open/share a file.
 * Android → Dart: onLink (a link shared to the app), pauseAll, timeout.
 */
class Bridge(private val app: Context, engine: FlutterEngine) {
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "grab/native")
    private val main = Handler(Looper.getMainLooper())
    private var dartReady = false
    private var pendingLink: String? = null

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "ready" -> {
                        dartReady = true
                        result.success(pendingLink)
                        pendingLink = null
                    }
                    "downloadsDir" -> result.success(downloadsDir())
                    "workDir" -> {
                        val d = File(app.getExternalFilesDir(null) ?: app.filesDir, "pieces")
                        d.mkdirs()
                        result.success(d.absolutePath)
                    }
                    "showProgress" -> {
                        DownloadService.show(
                            app,
                            call.argument<String>("title") ?: "",
                            call.argument<String>("text") ?: "",
                            call.argument<Int>("percent") ?: -1,
                            call.argument<String>("pauseLabel") ?: "Pause",
                        )
                        result.success(null)
                    }
                    "hideProgress" -> {
                        DownloadService.hide(app)
                        result.success(null)
                    }
                    "notifyDone" -> {
                        Notifications.done(
                            app,
                            call.argument<Int>("id") ?: 0,
                            call.argument<String>("title") ?: "",
                            call.argument<String>("text") ?: "",
                            call.argument<String>("path")!!,
                            call.argument<String>("mime"),
                        )
                        result.success(null)
                    }
                    "notifyFailed" -> {
                        Notifications.failed(
                            app,
                            call.argument<Int>("id") ?: 0,
                            call.argument<String>("title") ?: "",
                            call.argument<String>("text") ?: "",
                        )
                        result.success(null)
                    }
                    "scan" -> {
                        val path = call.argument<String>("path")!!
                        MediaScannerConnection.scanFile(app, arrayOf(path), null, null)
                        result.success(null)
                    }
                    "mux" -> {
                        val video = call.argument<String>("video")!!
                        val audio = call.argument<String>("audio")
                        val out = call.argument<String>("out")!!
                        // Long work: off the main thread, answer on it.
                        Thread {
                            val r = Muxer.mux(video, audio, out)
                            main.post { result.success(r) }
                        }.start()
                    }
                    "clip" -> result.success(clip(call.argument<Number>("since")?.toLong() ?: 0L))
                    "open" -> result.success(
                        open(call.argument<String>("path")!!, call.argument<String>("mime"), false),
                    )
                    "share" -> result.success(
                        open(call.argument<String>("path")!!, call.argument<String>("mime"), true),
                    )
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("native", e.message, null)
            }
        }
    }

    /** Download/Grab, or the app's own folder if that is not writable. */
    private fun downloadsDir(): String {
        @Suppress("DEPRECATION")
        val pub = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), "Grab")
        if ((pub.isDirectory || pub.mkdirs()) && pub.canWrite()) return pub.absolutePath
        val own = File(app.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: app.filesDir, "Grab")
        own.mkdirs()
        return own.absolutePath
    }

    /**
     * The text on the clipboard, only when it was copied after [since]
     * (so Android's "pasted from clipboard" note appears once per copy).
     * Returns {time, text} or {time} when nothing new.
     */
    private fun clip(since: Long): Map<String, Any?> {
        val cm = app.getSystemService(Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
        val desc = cm.primaryClipDescription ?: return mapOf("time" to since)
        val time = desc.timestamp
        if (time <= since) return mapOf("time" to since)
        if (!desc.hasMimeType(android.content.ClipDescription.MIMETYPE_TEXT_PLAIN) &&
            !desc.hasMimeType(android.content.ClipDescription.MIMETYPE_TEXT_URILIST)
        ) {
            return mapOf("time" to time)
        }
        val text = cm.primaryClip?.getItemAt(0)?.coerceToText(app)?.toString()
        return mapOf("time" to time, "text" to text)
    }

    fun send(method: String, arg: Any? = null) {
        main.post { channel.invokeMethod(method, arg) }
    }

    /** "Share" (text with a link) or "Open with" (a link). */
    fun handleIntent(intent: Intent?) {
        val link = linkFrom(intent) ?: return
        if (dartReady) send("onLink", link) else pendingLink = link
    }

    private fun linkFrom(intent: Intent?): String? {
        intent ?: return null
        return when (intent.action) {
            Intent.ACTION_VIEW -> intent.dataString?.takeIf { it.startsWith("http") }
            Intent.ACTION_SEND -> {
                val text = intent.getStringExtra(Intent.EXTRA_TEXT) ?: return null
                Regex("""https?://\S+""").find(text)?.value
            }
            else -> null
        }
    }

    fun uriFor(path: String): Uri =
        FileProvider.getUriForFile(app, "${app.packageName}.files", File(path))

    private fun open(path: String, mime: String?, share: Boolean): Boolean {
        val uri = uriFor(path)
        val type = mime ?: "*/*"
        val intent = if (share) {
            Intent(Intent.ACTION_SEND).setType(type).putExtra(Intent.EXTRA_STREAM, uri)
        } else {
            Intent(Intent.ACTION_VIEW).setDataAndType(uri, type)
        }
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        val chooser = Intent.createChooser(intent, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            app.startActivity(chooser)
            true
        } catch (e: ActivityNotFoundException) {
            false
        }
    }
}

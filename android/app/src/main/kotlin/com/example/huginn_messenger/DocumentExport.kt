package com.example.huginn_messenger

import android.app.Activity
import android.content.Intent
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import java.io.InputStream

/** The system picker grants write access to one document. Keep the pending
 * request with the engine across Activity recreation, never store its Activity. */
object DocumentExport {
    private const val REQUEST = 0x4847
    private class Pending(val reply: MethodChannel.Result, val source: () -> InputStream)
    private var pending: Pending? = null

    @Suppress("DEPRECATION")
    fun start(
        activity: Activity?,
        name: String,
        mime: String,
        reply: MethodChannel.Result,
        source: () -> InputStream,
    ) {
        if (activity == null || pending != null) {
            reply.error("EXPORT_BUSY", "A document picker is not available", null)
            return
        }
        pending = Pending(reply, source)
        try {
            activity.startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = if (mime == "*/*") "application/octet-stream" else mime
                putExtra(Intent.EXTRA_TITLE, name.substringAfterLast('/').substringAfterLast('\\'))
            }, REQUEST)
        } catch (error: Exception) {
            pending = null
            reply.error("EXPORT_FAILED", error.message, null)
        }
    }

    fun complete(activity: Activity, code: Int, result: Int, data: Intent?): Boolean {
        if (code != REQUEST) return false
        val current = pending ?: return false
        pending = null
        val uri = data?.data
        if (result != Activity.RESULT_OK || uri == null) {
            current.reply.success(null)
            return true
        }
        val resolver = activity.applicationContext.contentResolver
        val main = Handler(Looper.getMainLooper())
        Thread({
            try {
                current.source().use { input ->
                    val stream = resolver.openOutputStream(uri, "wt")
                        ?: throw IllegalStateException("Could not open document")
                    stream.use { input.copyTo(it) }
                }
                main.post { current.reply.success(uri.toString()) }
            } catch (error: Exception) {
                main.post { current.reply.error("EXPORT_FAILED", error.message, null) }
            }
        }, "HuginnDocumentExport").start()
        return true
    }
}

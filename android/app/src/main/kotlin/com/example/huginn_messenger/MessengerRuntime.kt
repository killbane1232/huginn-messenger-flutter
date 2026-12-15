package com.example.huginn_messenger

import android.content.Intent
import android.content.ContentValues
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.Settings
import android.provider.MediaStore
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import io.flutter.embedding.engine.dart.DartExecutor
import java.lang.ref.WeakReference

/** One engine/core per process. Activities attach a view; the service owns lifetime. */
object MessengerRuntime {
    private const val BACKGROUND_CHANNEL = "com.example.huginn_messenger/background"
    private const val PLATFORM_CHANNEL = "com.example.huginn_messenger/platform"
    private var engine: FlutterEngine? = null
    private var activity: WeakReference<MainActivity>? = null

    fun attach(value: MainActivity) { activity = WeakReference(value) }
    fun detach(value: MainActivity) { if (activity?.get() === value) activity = null }

    fun ensure(context: Context): FlutterEngine {
        engine?.let { return it }
        val appContext = context.applicationContext
        val flutterEngine = FlutterEngine(appContext)
        engine = flutterEngine
        val background = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BACKGROUND_CHANNEL)
        background.setMethodCallHandler { call, result ->
            when (call.method) {
                "hasActivity" -> result.success(activity?.get() != null)
                "startService" -> {
                    try {
                        val intent = Intent(appContext, BackgroundService::class.java)
                        if (!BackgroundService.running) ContextCompat.startForegroundService(appContext, intent)
                        result.success(true)
                    } catch (e: Exception) { result.error("SERVICE_START_FAILED", e.message, null) }
                }
                "stopService" -> {
                    appContext.stopService(Intent(appContext, BackgroundService::class.java))
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PLATFORM_CHANNEL).setMethodCallHandler { call, result ->
            val context = activity?.get() ?: appContext
            when (call.method) {
                "setRnsMulticastEnabled" -> {
                    try {
                        RnsMulticast.setEnabled(appContext, call.argument<Boolean>("enabled") == true)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("RNS_MULTICAST_FAILED", e.message, null)
                    }
                }
                "exportFile" -> {
                    val path = call.argument<String>("path")
                    val name = call.argument<String>("name")
                    if (path == null || name == null) {
                        result.error("INVALID_ARG", "Expected a file and display name", null)
                    } else {
                        DocumentExport.start(activity?.get(), name, getMimeType(name), result) {
                            File(path).inputStream()
                        }
                    }
                }
                "saveQrCodeToDownloads" -> {
                    val name = call.argument<String>("name")
                    val bytes = call.argument<ByteArray>("bytes")
                    if (name == null || !Regex("huginn-peer-[0-9]+\\.png").matches(name) ||
                        bytes == null || bytes.isEmpty()) {
                        result.error("INVALID_ARG", "Expected a peer QR PNG", null)
                        return@setMethodCallHandler
                    }
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            val resolver = appContext.contentResolver
                            val values = ContentValues().apply {
                                put(MediaStore.Downloads.DISPLAY_NAME, name)
                                put(MediaStore.Downloads.MIME_TYPE, "image/png")
                                put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/Huginn")
                                put(MediaStore.Downloads.IS_PENDING, 1)
                            }
                            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                                ?: throw IllegalStateException("Could not create download")
                            try {
                                val stream = resolver.openOutputStream(uri)
                                    ?: throw IllegalStateException("Could not open download")
                                stream.use { it.write(bytes) }
                                val published = resolver.update(uri, ContentValues().apply {
                                    put(MediaStore.Downloads.IS_PENDING, 0)
                                }, null, null)
                                check(published == 1) { "Could not publish download" }
                            } catch (e: Exception) {
                                resolver.delete(uri, null, null)
                                throw e
                            }
                            result.success(uri.toString())
                        } else {
                            DocumentExport.start(activity?.get(), name, "image/png", result) {
                                bytes.inputStream()
                            }
                        }
                    } catch (e: Exception) {
                        result.error("SAVE_QR_FAILED", e.message, null)
                    }
                }
                "installUpdate" -> {
                    val path = call.argument<String>("path")
                    if (path == null) {
                        result.error("INVALID_ARG", "path is required", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val file = File(path).canonicalFile
                        if (!file.isFile || file.extension != "apk" ||
                            !file.path.startsWith(context.cacheDir.canonicalPath + File.separator)) {
                            result.error("INVALID_PACKAGE", "Expected an APK in the app cache", null)
                            return@setMethodCallHandler
                        }
                        val archive = context.packageManager.getPackageArchiveInfo(file.path, 0)
                        if (archive?.packageName != context.packageName) {
                            result.error("INVALID_PACKAGE", "The APK is not a Huginn update", null)
                            return@setMethodCallHandler
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            !context.packageManager.canRequestPackageInstalls()) {
                            context.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES).apply {
                                data = Uri.parse("package:${context.packageName}")
                            })
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
                        context.startActivity(Intent(Intent.ACTION_VIEW).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        })
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("INSTALL_FAILED", e.message, null)
                    }
                }
                "openUrl" -> {
                    val uri = call.argument<String>("url")?.let(Uri::parse)
                    if (uri == null || uri.scheme !in listOf("https", "http", "mailto")) {
                        result.success(false)
                    } else {
                        try {
                            context.startActivity(Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                }
                "openFile" -> {
                    val path = call.argument<String>("path")
                    if (path == null) {
                        result.error("INVALID_ARG", "path is required", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val file = File(path)
                        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, getMimeType(path))
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        // Package visibility can hide a compatible viewer from resolveActivity.
                        context.startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("OPEN_FAILED", e.message, null)
                    }
                }
                "openNotificationSettings" -> {
                    val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                        putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    context.startActivity(intent)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        val connectivity = appContext.getSystemService(ConnectivityManager::class.java)
        connectivity.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    background.invokeMethod("networkChanged", null)
                }
            }
        })
        flutterEngine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        return flutterEngine
    }

    private fun getMimeType(path: String): String {
        val ext = path.substringAfterLast('.', "").lowercase()
        return when (ext) {
            "jpg", "jpeg" -> "image/jpeg"
            "png" -> "image/png"
            "gif" -> "image/gif"
            "webp" -> "image/webp"
            "mp4" -> "video/mp4"
            "mkv" -> "video/x-matroska"
            "mp3" -> "audio/mpeg"
            "wav" -> "audio/wav"
            "pdf" -> "application/pdf"
            "doc", "docx" -> "application/msword"
            "txt" -> "text/plain"
            "zip" -> "application/zip"
            else -> "*/*"
        }
    }
}

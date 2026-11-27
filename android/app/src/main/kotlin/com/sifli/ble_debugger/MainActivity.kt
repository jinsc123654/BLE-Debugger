package com.sifli.ble_debugger

import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.content.BroadcastReceiver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Log
import android.view.Display
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.nio.charset.StandardCharsets
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 请求系统允许的最高屏幕刷新率（如 120Hz），避免长期锁在 60Hz。
 * 并提供保存文本到「Download/软件名」目录的通道。
 */
class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        preferHighestRefreshRate()
    }

    override fun onResume() {
        super.onResume()
        preferHighestRefreshRate()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "saveToDownloads" -> {
                    val fileName = call.argument<String>("fileName")
                    val subDir = call.argument<String>("subDir") ?: "BLE调试助手"
                    val mime = call.argument<String>("mimeType") ?: "text/plain"
                    val bytesArg = call.argument<ByteArray>("bytes")
                    val content = call.argument<String>("content")
                    if (fileName.isNullOrBlank()) {
                        result.error("ARG", "fileName required", null)
                        return@setMethodCallHandler
                    }
                    val bytes = when {
                        bytesArg != null -> bytesArg
                        content != null -> content.toByteArray(StandardCharsets.UTF_8)
                        else -> {
                            result.error("ARG", "bytes or content required", null)
                            return@setMethodCallHandler
                        }
                    }
                    try {
                        val path = saveBytesToDownloads(fileName, bytes, subDir, mime)
                        result.success(path)
                    } catch (e: Exception) {
                        result.error("SAVE_FAILED", e.message, null)
                    }
                }
                "openUrl" -> {
                    val url = call.argument<String>("url")
                    if (url.isNullOrBlank()) {
                        result.error("ARG", "url required", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val intent = Intent(Intent.ACTION_VIEW, android.net.Uri.parse(url))
                        intent.addCategory(Intent.CATEGORY_BROWSABLE)
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("OPEN_FAILED", e.message, null)
                    }
                }
                "setBluetoothAdapterName" -> {
                    val name = call.argument<String>("name")
                    if (name.isNullOrBlank()) {
                        result.error("ARG", "name required", null)
                        return@setMethodCallHandler
                    }
                    setBluetoothAdapterName(name, result)
                }
                else -> result.notImplemented()
            }
        }

        // adb 触发的 LE Audio ASCS 测试入口：把原生命令总线接到 Flutter 侧
        // LeaTestBridge（lib/ble/lea_test_bridge.dart）。
        val leaChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            LeaCommandBus.CHANNEL,
        )
        leaChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                // Dart 侧日志镜像到 logcat tag LEA_TEST，便于 `adb logcat -s LEA_TEST` 观察。
                "log" -> {
                    val message = call.argument<String>("message") ?: ""
                    Log.i(LeaCommandBus.TAG, "dart $message")
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        LeaCommandBus.attach(leaChannel)
    }

    /**
     * 支持 `am start -n .../.MainActivity -e op ...` 在应用已在前台时触发；
     * 常用路径仍是广播 → [LeaTestReceiver]。
     */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val command = LeaTestReceiver.parseIntent(intent) ?: return
        Log.i(LeaCommandBus.TAG, "new intent op=${command["op"]}")
        LeaCommandBus.enqueue(command)
    }

    override fun onDestroy() {
        LeaCommandBus.detach()
        super.onDestroy()
    }

    /**
     * 设置蓝牙适配器名称。已相同时立即成功，避免等不到
     * [BluetoothAdapter.ACTION_LOCAL_NAME_CHANGED] 而永久挂起
     * （bluetooth_low_energy 插件的 setName 在 MIUI 上常见此问题）。
     */
    private fun setBluetoothAdapterName(name: String, result: MethodChannel.Result) {
        val adapter = bluetoothAdapter()
        if (adapter == null) {
            result.error("NO_ADAPTER", "BluetoothAdapter unavailable", null)
            return
        }
        @Suppress("DEPRECATION")
        if (adapter.name == name) {
            result.success(name)
            return
        }

        val done = AtomicBoolean(false)
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (!done.compareAndSet(false, true)) return
                try {
                    unregisterReceiver(this)
                } catch (_: Exception) {
                }
                @Suppress("DEPRECATION")
                result.success(adapter.name ?: name)
            }
        }
        val filter = IntentFilter(BluetoothAdapter.ACTION_LOCAL_NAME_CHANGED)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(receiver, filter, Context.RECEIVER_EXPORTED)
            } else {
                registerReceiver(receiver, filter)
            }
        } catch (e: Exception) {
            result.error("REGISTER", e.message, null)
            return
        }

        Handler(Looper.getMainLooper()).postDelayed({
            if (!done.compareAndSet(false, true)) return@postDelayed
            try {
                unregisterReceiver(receiver)
            } catch (_: Exception) {
            }
            @Suppress("DEPRECATION")
            val current = adapter.name
            if (current == name) {
                result.success(current)
            } else {
                result.error(
                    "TIMEOUT",
                    "setName timeout, current=$current want=$name",
                    null,
                )
            }
        }, 2500)

        @Suppress("DEPRECATION")
        val ok = try {
            adapter.setName(name)
        } catch (e: SecurityException) {
            if (done.compareAndSet(false, true)) {
                try {
                    unregisterReceiver(receiver)
                } catch (_: Exception) {
                }
                result.error("PERMISSION", e.message, null)
            }
            return
        }
        if (!ok && done.compareAndSet(false, true)) {
            try {
                unregisterReceiver(receiver)
            } catch (_: Exception) {
            }
            result.error("FAILED", "adapter.setName returned false", null)
        }
    }

    private fun bluetoothAdapter(): BluetoothAdapter? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            (getSystemService(BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter
        } else {
            @Suppress("DEPRECATION")
            BluetoothAdapter.getDefaultAdapter()
        }
    }

    /**
     * 保存到公共 Download/[subDir]/[fileName]，文件管理器可见。
     * @return 可读路径描述，如 Download/BLE调试助手/xxx.bin
     */
    private fun saveBytesToDownloads(
        fileName: String,
        bytes: ByteArray,
        subDir: String,
        mimeType: String,
    ): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                put(MediaStore.Downloads.MIME_TYPE, mimeType)
                put(
                    MediaStore.Downloads.RELATIVE_PATH,
                    "${Environment.DIRECTORY_DOWNLOADS}/$subDir",
                )
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val resolver = applicationContext.contentResolver
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("MediaStore insert failed")
            resolver.openOutputStream(uri)?.use { out ->
                out.write(bytes)
                out.flush()
            } ?: throw IllegalStateException("openOutputStream failed")
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return "${Environment.DIRECTORY_DOWNLOADS}/$subDir/$fileName"
        }

        @Suppress("DEPRECATION")
        val downloads = Environment.getExternalStoragePublicDirectory(
            Environment.DIRECTORY_DOWNLOADS,
        )
        val dir = File(downloads, subDir)
        if (!dir.exists() && !dir.mkdirs()) {
            throw IllegalStateException("mkdir failed: ${dir.absolutePath}")
        }
        val file = File(dir, fileName)
        FileOutputStream(file).use { it.write(bytes) }
        return file.absolutePath
    }

    private fun preferHighestRefreshRate() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        val display: Display = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display ?: return
        } else {
            @Suppress("DEPRECATION")
            windowManager.defaultDisplay
        }
        val best = display.supportedModes.maxByOrNull { it.refreshRate } ?: return
        val lp = window.attributes
        if (lp.preferredDisplayModeId != best.modeId) {
            lp.preferredDisplayModeId = best.modeId
            window.attributes = lp
        }
    }

    companion object {
        private const val CHANNEL = "ble_debugger/files"
    }
}

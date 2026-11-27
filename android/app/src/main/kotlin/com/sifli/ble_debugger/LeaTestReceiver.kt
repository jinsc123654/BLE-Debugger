package com.sifli.ble_debugger

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import java.util.ArrayDeque

/**
 * adb 触发的 LE Audio ASCS 测试入口。
 *
 * 广播只负责解析 extra 并把命令投递到 Flutter 侧 [LeaTestBridge]；
 * `onReceive` 立即返回，不等待 BLE 操作。
 *
 * 用法（Android 8+ 隐式广播受限，必须显式 -n）：
 * ```
 * adb shell am broadcast -a com.sifli.ble_debugger.LEA \
 *   -n com.sifli.ble_debugger/.LeaTestReceiver --es op status
 * ```
 */
class LeaTestReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val command = parseIntent(intent)
        if (command == null) {
            Log.w(LeaCommandBus.TAG, "ignore intent action=${intent.action}: missing op extra")
            return
        }
        val extras = command.entries.joinToString(",") { "${it.key}=${it.value}" }
        Log.i(LeaCommandBus.TAG, "broadcast op=${command["op"]} extras=($extras)")
        LeaCommandBus.enqueue(command)
    }

    companion object {
        /** 与 AndroidManifest.xml 中 receiver 的 intent-filter action 保持一致。 */
        const val ACTION_LEA = "com.sifli.ble_debugger.LEA"

        /**
         * 解析广播/启动 Intent 中的测试参数；`op` 缺失时返回 null。
         *
         * 数值参数同时兼容 `--ei`（Int）与 `--es`（String，含 0x 十六进制），
         * 只把实际传入的键放进结果，缺省值由 Flutter 侧统一补齐。
         */
        fun parseIntent(intent: Intent): Map<String, Any?>? {
            val op = readString(intent, "op")
                ?.trim()
                ?.lowercase()
                ?.takeIf { it.isNotEmpty() }
                ?: return null

            val command = linkedMapOf<String, Any?>("op" to op)
            readString(intent, "addr")
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?.let { command["addr"] = it }
            readString(intent, "cfg")
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?.let { command["cfg"] = it }
            readString(intent, "meta")
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?.let { command["meta"] = it }

            readInt(intent, "ase")?.let { command["ase"] = it }
            readInt(intent, "cig")?.let { command["cig"] = it }
            readInt(intent, "cis")?.let { command["cis"] = it }
            readInt(intent, "sdu_interval")?.let { command["sdu_interval"] = it }
            readInt(intent, "max_sdu")?.let { command["max_sdu"] = it }
            readInt(intent, "rtn")?.let { command["rtn"] = it }
            readInt(intent, "latency")?.let { command["latency"] = it }
            readInt(intent, "pd")?.let { command["pd"] = it }
            // 可选扩展：Config Codec 的 PHY 字节（默认 0x02 = LE 2M）。
            readInt(intent, "phy")?.let { command["phy"] = it }
            return command
        }

        @Suppress("DEPRECATION")
        private fun readRaw(intent: Intent, key: String): Any? = intent.extras?.get(key)

        private fun readString(intent: Intent, key: String): String? {
            return when (val value = readRaw(intent, key)) {
                null -> null
                is String -> value
                else -> value.toString()
            }
        }

        private fun readInt(intent: Intent, key: String): Int? {
            return when (val value = readRaw(intent, key)) {
                null -> null
                is Int -> value
                is Number -> value.toInt()
                is String -> {
                    val text = value.trim()
                    if (text.startsWith("0x", ignoreCase = true)) {
                        text.substring(2).toIntOrNull(16)
                    } else {
                        text.toIntOrNull()
                    }
                }
                else -> null
            }
        }
    }
}

/**
 * 原生 → Flutter 的命令总线。
 *
 * Android 侧 `MethodChannel` 只有在 Activity/FlutterEngine 起来后才可用；
 * 此前收到的广播命令先入内存队列（容量 [MAX_PENDING]，丢弃最旧），
 * Activity attach 后按顺序 [takePending] 投递。进程被杀则队列丢失。
 *
 * 所有操作都 post 到主线程，`MethodChannel` 调用与队列访问因此天然串行。
 */
object LeaCommandBus {
    /** logcat 统一过滤 tag。 */
    const val TAG = "LEA_TEST"

    /** Flutter 侧 MethodChannel 名称（lib/ble/lea_test_bridge.dart）。 */
    const val CHANNEL = "ble_debugger/lea"

    private const val MAX_PENDING = 32

    private val mainHandler = Handler(Looper.getMainLooper())
    private val pending = ArrayDeque<Map<String, Any?>>()
    private var channel: MethodChannel? = null

    /** 绑定 Flutter 通道并立刻投递积压命令。 */
    fun attach(methodChannel: MethodChannel) {
        mainHandler.post {
            channel = methodChannel
            Log.i(TAG, "channel attached, pending=${pending.size}")
            takePending()
        }
    }

    /** Activity 销毁时解绑；之后的命令重新入队。 */
    fun detach() {
        mainHandler.post {
            if (channel != null) {
                Log.i(TAG, "channel detached")
            }
            channel = null
        }
    }

    /** 投递一条命令；通道未就绪时入队。 */
    fun enqueue(command: Map<String, Any?>) {
        mainHandler.post {
            if (channel != null) {
                invoke(command)
            } else {
                if (pending.size >= MAX_PENDING) {
                    pending.removeFirst()
                }
                pending.addLast(command)
                Log.i(
                    TAG,
                    "channel not attached, queued op=${command["op"]} pending=${pending.size}",
                )
            }
        }
    }

    private fun takePending() {
        while (pending.isNotEmpty()) {
            invoke(pending.removeFirst())
        }
    }

    private fun invoke(command: Map<String, Any?>) {
        val methodChannel = channel ?: return
        try {
            methodChannel.invokeMethod(
                "leaCommand",
                command,
                object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        Log.i(TAG, "delivered op=${command["op"]} result=$result")
                    }

                    override fun error(code: String, message: String?, details: Any?) {
                        Log.e(
                            TAG,
                            "delivery failed op=${command["op"]} code=$code message=$message",
                        )
                    }

                    override fun notImplemented() {
                        Log.e(TAG, "delivery failed op=${command["op"]}: notImplemented")
                    }
                },
            )
        } catch (e: Exception) {
            Log.e(TAG, "delivery failed op=${command["op"]}: $e")
        }
    }
}

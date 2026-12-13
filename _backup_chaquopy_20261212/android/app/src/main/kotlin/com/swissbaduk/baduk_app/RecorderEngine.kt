package com.swissbaduk.baduk_app

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.chaquo.python.Python
import com.chaquo.python.android.AndroidPlatform
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 폰 안 기록기 엔진(12-12): 카메라 장면을 파이썬 엔진(phone.py → recorder.live)에 넣고 기보를 받는다.
 * 엔진은 한 줄기에서만 돈다. 앞 장을 아직 읽는 중이면 새 장은 버린다(busy).
 */
object RecorderEngine {
    private val exec = Executors.newSingleThreadExecutor()
    private val busy = AtomicBoolean(false)
    private val main = Handler(Looper.getMainLooper())

    private fun py(ctx: Context): com.chaquo.python.PyObject {
        if (!Python.isStarted()) Python.start(AndroidPlatform(ctx))
        return Python.getInstance().getModule("phone")
    }

    fun selftest(ctx: Context, dir: String) {
        OrtRunner.context = ctx.applicationContext
        exec.execute {
            try {
                android.util.Log.i("RecSelfTest", "start $dir")
                val r = py(ctx).callAttr("selftest", dir).toString()
                android.util.Log.i("RecSelfTest", "done $r")
            } catch (e: Throwable) {
                android.util.Log.e("RecSelfTest", "fail " + e.toString().take(3000))
            }
        }
    }

    fun register(ctx: Context, messenger: BinaryMessenger) {
        OrtRunner.context = ctx.applicationContext
        MethodChannel(messenger, "recorder/live").setMethodCallHandler { call, result ->
            fun reply(block: () -> Any?) {
                exec.execute {
                    try {
                        val v = block()
                        main.post { result.success(v) }
                    } catch (e: Throwable) {
                        main.post { result.error("engine", e.toString().take(2000), null) }
                    }
                }
            }
            when (call.method) {
                "start" -> reply { py(ctx).callAttr("start", call.argument<Double>("rate") ?: 2.0).toBoolean() }
                "feed" -> {
                    if (!busy.compareAndSet(false, true)) { result.success(-1); return@setMethodCallHandler }
                    val a = call.arguments as Map<*, *>
                    exec.execute {
                        try {
                            val n = py(ctx).callAttr("feed", a["t"], a["y"], a["u"], a["v"], a["w"], a["h"],
                                a["ys"], a["uvs"], a["ups"]).toInt()
                            main.post { result.success(n) }
                        } catch (e: Throwable) {
                            main.post { result.error("engine", e.toString().take(2000), null) }
                        } finally {
                            busy.set(false)
                        }
                    }
                }
                "sgf" -> reply { py(ctx).callAttr("sgf", call.argument<Boolean>("final") ?: false).toString() }
                "moves" -> reply { py(ctx).callAttr("moves").toInt() }
                "stats" -> reply { py(ctx).callAttr("stats").toString() }
                "warmup" -> reply { py(ctx); true }
                else -> result.notImplemented()
            }
        }
    }
}

package com.swissbaduk.baduk_app

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import android.os.StatFs
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity: FlutterFragmentActivity() {
    // 기록기 로그용: 배터리·온도·저장공간·메모리를 한 번에 읽는다(12-12, 폰 상태를 서버 로그로 보기 위해)
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        RecorderEngine.register(this, flutterEngine.dartExecutor.binaryMessenger)
        // 개발용 자가 시험: adb shell am start ... --es rec_selftest <폴더> (결과는 logcat RecSelfTest)
        intent?.getStringExtra("rec_selftest")?.let { dir -> RecorderEngine.selftest(this, dir) }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "recorder/sys").setMethodCallHandler { call, result ->
            if (call.method != "snapshot") { result.notImplemented(); return@setMethodCallHandler }
            try {
                val m = HashMap<String, Any?>()
                val bat = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
                if (bat != null) {
                    val lv = bat.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
                    val sc = bat.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
                    m["battery"] = if (lv >= 0 && sc > 0) lv * 100 / sc else null
                    m["batteryTempC"] = bat.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0) / 10.0
                    m["charging"] = bat.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0
                }
                val st = StatFs(filesDir.absolutePath)
                m["freeMB"] = st.availableBytes / 1048576
                m["totalMB"] = st.totalBytes / 1048576
                val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                val mi = ActivityManager.MemoryInfo(); am.getMemoryInfo(mi)
                m["memFreeMB"] = mi.availMem / 1048576
                m["memLow"] = mi.lowMemory
                val rt = Runtime.getRuntime()
                m["appHeapMB"] = (rt.totalMemory() - rt.freeMemory()) / 1048576
                if (Build.VERSION.SDK_INT >= 29) {
                    val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                    m["thermal"] = pm.currentThermalStatus   // 0 정상 … 3 심함 이상
                    m["powerSave"] = pm.isPowerSaveMode
                }
                m["model"] = Build.MODEL
                m["android"] = Build.VERSION.RELEASE
                result.success(m)
            } catch (e: Exception) {
                result.error("sys", e.toString(), null)
            }
        }
    }
}

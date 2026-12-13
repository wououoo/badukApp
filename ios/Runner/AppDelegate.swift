import UIKit
import Flutter
import os

@UIApplicationMain
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if let r = self.registrar(forPlugin: "RecorderSys") {
      setupRecorderSys(r.messenger())
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // 기록기 "recorder/sys" 채널 — 안드로이드 MainActivity.kt 와 같은 이름·같은 키.
  // iOS 는 앱이 집중 모드(방해금지)를 켤 수 없다 → dnd* 는 "권한 없음/못 함"으로 답하고, 안내는 Dart(RecDnd) 가 한다.
  private func setupRecorderSys(_ messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "recorder/sys", binaryMessenger: messenger)
    ch.setMethodCallHandler { call, result in
      switch call.method {
      case "dndGranted": result(false)
      case "dndGet": result(1)  // 안드로이드 INTERRUPTION_FILTER_ALL(꺼짐)과 같은 값
      case "dndSet": result(false)
      case "dndOpenSettings", "openSettings":
        // 집중 모드 화면으로 바로 가는 공개 URL 은 없다 → 이 앱 설정 화면
        if let url = URL(string: UIApplication.openSettingsURLString) {
          UIApplication.shared.open(url, options: [:], completionHandler: nil)
          result(true)
        } else {
          result(false)
        }
      case "snapshot": result(AppDelegate.snapshot())
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func snapshot() -> [String: Any] {
    var m = [String: Any]()
    let dev = UIDevice.current
    dev.isBatteryMonitoringEnabled = true
    if dev.batteryLevel >= 0 { m["battery"] = Int(dev.batteryLevel * 100) }
    m["charging"] = dev.batteryState == .charging || dev.batteryState == .full
    // iOS 는 배터리 온도를 주지 않는다(batteryTempC 없음). thermalState 를 안드로이드 THERMAL_STATUS 숫자에 맞춘다.
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: m["thermal"] = 0
    case .fair: m["thermal"] = 1
    case .serious: m["thermal"] = 3
    case .critical: m["thermal"] = 4
    @unknown default: break
    }
    m["powerSave"] = ProcessInfo.processInfo.isLowPowerModeEnabled
    if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()) {
      if let free = attrs[.systemFreeSize] as? NSNumber { m["freeMB"] = free.int64Value / 1048576 }
      if let total = attrs[.systemSize] as? NSNumber { m["totalMB"] = total.int64Value / 1048576 }
    }
    if #available(iOS 13.0, *) {
      m["memFreeMB"] = Int(os_proc_available_memory() / 1048576)  // 이 앱이 더 쓸 수 있는 양
    }
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    if kr == KERN_SUCCESS { m["pssMB"] = Int(info.phys_footprint / 1048576) }  // 안드로이드 PSS 에 가까운 값
    var sys = utsname()
    uname(&sys)
    m["model"] = withUnsafePointer(to: &sys.machine) {
      $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
    }
    m["ios"] = dev.systemVersion
    return m
  }
}

import AVFAudio
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let hold = HoldWatcher()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    FlutterEventChannel(
      name: "remote_assist/hold", binaryMessenger: engineBridge.applicationRegistrar.messenger()
    ).setStreamHandler(hold)
  }
}

/// 電話などに音声を使われて、話せなくなったかを、変わったときに伝える。
///
/// 電話かどうかを知るCallKitは、中国のApp Storeでは使えないので、音声の中断で判断する。
final class HoldWatcher: NSObject, FlutterStreamHandler {
  private var events: FlutterEventSink?
  private var held = false

  func onListen(withArguments arguments: Any?, eventSink: @escaping FlutterEventSink) -> FlutterError? {
    events = eventSink
    held = false
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification, object: nil)
    center.addObserver(
      self, selector: #selector(shown), name: UIApplication.didBecomeActiveNotification, object: nil)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    NotificationCenter.default.removeObserver(self)
    events = nil
    return nil
  }

  @objc private func interrupted(_ notification: Notification) {
    guard let info = notification.userInfo,
      let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
      let type = AVAudioSession.InterruptionType(rawValue: raw)
    else { return }
    // 止められていたアプリが動き出したときにも、過ぎた中断が知らされる
    let reason = info[AVAudioSessionInterruptionReasonKey] as? UInt
    if type == .began, reason == AVAudioSession.InterruptionReason.appWasSuspended.rawValue { return }
    tell(type == .began)
  }

  /// 中断が終わったことは、知らされないことがある。画面に戻ったとき、音声を使えるなら終わっている。
  @objc private func shown() {
    guard held else { return }
    do {
      try AVAudioSession.sharedInstance().setActive(true)
      tell(false)
    } catch {
      // 電話が続いている
    }
  }

  /// 音声の知らせは、画面の処理とは別の流れで届くことがある。
  private func tell(_ held: Bool) {
    DispatchQueue.main.async { [self] in
      guard held != self.held else { return }
      self.held = held
      events?(held)
    }
  }
}

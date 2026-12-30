import AVFAudio
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let hold = HoldWatcher()
  private let alerts = Alerts()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    FlutterEventChannel(name: "remote_assist/hold", binaryMessenger: messenger).setStreamHandler(hold)
    FlutterMethodChannel(name: "remote_assist/alerts", binaryMessenger: messenger)
      .setMethodCallHandler { [alerts] call, result in
        let info = call.arguments as? [String: Any]
        if let sound = info?["sound"] as? FlutterStandardTypedData {
          alerts.play(sound.data, lost: info?["lost"] as? Bool ?? true)
        }
        result(nil)
      }
  }
}

/// 通信が切れたことと、戻ったことを、音と振動で知らせる。
///
/// 通話の音声の設定は変えない。変えると、通話の音が止まることがある。
final class Alerts {
  private var player: AVAudioPlayer?

  func play(_ sound: Data, lost: Bool) {
    do {
      // マイクを使っている間も、振動させる
      try AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)
      player = try AVAudioPlayer(data: sound)
      player?.play()
    } catch {
      NSLog("could not play the alert: \(error)")
    }
    UINotificationFeedbackGenerator().notificationOccurred(lost ? .warning : .success)
  }
}

/// 電話などに音声を使われて、話せなくなったかを、変わったときに伝える。
///
/// 電話かどうかを知るCallKitは、中国のApp Storeでは使えないので、音声の中断で判断する。
final class HoldWatcher: NSObject, FlutterStreamHandler {
  private var events: FlutterEventSink?
  private var held = false
  private var awake = UIBackgroundTaskIdentifier.invalid
  private var rest: Task<Void, Never>?

  func onListen(withArguments arguments: Any?, eventSink: @escaping FlutterEventSink) -> FlutterError? {
    events = eventSink
    held = false
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification, object: nil)
    center.addObserver(
      self, selector: #selector(shown), name: UIApplication.didBecomeActiveNotification, object: nil)
    center.addObserver(
      self, selector: #selector(rebuilding), name: .AVAudioEngineConfigurationChange, object: nil)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    NotificationCenter.default.removeObserver(self)
    events = nil
    DispatchQueue.main.async { [self] in letSleep() }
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
      guard events != nil, held != self.held else { return }
      self.held = held
      stayAwake()
      events?(held)
    }
  }

  @objc private func rebuilding() {
    DispatchQueue.main.async { [self] in
      if events != nil { stayAwake() }
    }
  }

  /// 裏のアプリは、音を使っている間だけ動ける。電話の後やイヤホンの付け外しで音声の装置を
  /// 作り直すと、その一瞬でOSに止められ、アプリに戻るまで通話できないので、猶予をもらう。
  /// ふつうは数秒で戻る。端末が混んで遅れても間に合うように、OSが許す約30秒の手前まで待つ。
  @MainActor private func stayAwake() {
    let app = UIApplication.shared, last = awake
    awake = app.beginBackgroundTask(withName: "call audio") { [weak self] in self?.letSleep() }
    if last != .invalid { app.endBackgroundTask(last) }
    rest?.cancel()
    rest = nil
    // 電話の間は、OSが許すだけ動き続ける。短い電話なら、通話から抜けずに済む
    if held { return }
    rest = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 25_000_000_000)
      if !Task.isCancelled { self?.letSleep() }
    }
  }

  @MainActor private func letSleep() {
    rest?.cancel()
    rest = nil
    if awake != .invalid { UIApplication.shared.endBackgroundTask(awake) }
    awake = .invalid
  }
}

import AVFAudio
import XCTest

/// シミュレーターに入っているアプリを操作し、通話中に起きることを試す。
///
/// 映像と音声の量は、相手役（peer.py）と音声の測定（audio.py）が、同じ時刻で記録する。
/// 着信やイヤホンは、アプリに差し込んだ部品（probe.m）が起こす。Macの側の操作は、host.py に頼む。
@MainActor
final class CallTests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.example.remoteAssist")
    private let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let settings = ProcessInfo.processInfo.environment
    private lazy var scenario = settings["SCENARIO"] ?? "test"
    private lazy var folder = URL(fileURLWithPath: settings["OUTPUT"] ?? NSTemporaryDirectory())

    override func setUp() async throws { continueAfterFailure = false }

    func testWatch() throws {
        try startWatching()
        leave("ホームに戻った", for: 45, by: { XCUIDevice.shared.press(.home) }, back: {})
        leave("画面を閉じた", for: 45, by: lock, back: unlock)
        try end()
    }

    func testBroadcast() throws {
        try startBroadcast()
        leave("ホームに戻った", for: 45, by: { XCUIDevice.shared.press(.home) }, back: {})
        leave("画面を閉じた", for: 45, by: lock, back: unlock)
        try end()
    }

    /// 画面を閉じたまま長く話す。比べるため、通話が終わった後にホームに戻ると、OSに止められるかも見る。
    func testLong() throws {
        try startWatching()
        leave("画面を閉じた", for: 330, by: lock, back: unlock)
        try end()
        XCUIDevice.shared.press(.home)
        say("★ 通話が終わった後に、ホームに戻った")
        for _ in 0..<12 {
            sleep(5)
            say("アプリの状態: \(state)")
            if app.state == .runningBackgroundSuspended { break }
        }
    }

    /// 通話中に電話がかかってくる。
    func testPhone() throws {
        try startBroadcast()

        signal("call.begin")
        say("★ 電話がかかってきた（アプリを開いたまま）")
        wait(8)
        signal("call.end")
        say("★ 電話を断った")
        wait(18)
        describe("電話を断った後")

        XCUIDevice.shared.press(.home)
        say("★ ホームに戻った")
        wait(5)
        signal("call.begin")
        say("★ 電話がかかってきた（アプリは裏）")
        wait(10)
        signal("call.end")
        say("★ 電話が切れた（アプリは裏のまま）")
        wait(18)
        app.activate()
        say("★ アプリに戻った")
        wait(10)
        describe("裏で電話を受けた後")

        for seconds in [30, 100] {
            signal("call.begin")
            XCUIDevice.shared.press(.home)
            say("★ 電話に出た")
            wait(5)
            ask("アプリを止める") // 電話の間は音声が使えないので、裏のアプリはOSに止められる
            wait(seconds)
            ask("アプリを動かす")
            signal("call.end")
            app.activate()
            say("★ \(seconds)秒話して、アプリに戻った")
            for _ in 0..<5 {
                wait(6)
                describe("\(seconds)秒の電話の後")
            }
        }

        playElsewhere()
        wait(12)
        describe("ほかのアプリが音を出した後")
        try end()
    }

    /// イヤホンの付け外し、音声装置の切り替え、スピーカーの音のマイクへの回り込み。
    func testHeadset() throws {
        try startWatching()
        ask("回り込みを入れる")
        say("★ スピーカーの音がマイクに入るようにした")
        wait(25)
        for (name, what) in [("bluetooth", "Bluetoothのイヤホン"), ("earpods", "有線のイヤホン")] {
            signal(name)
            say("★ \(what)をつないだ")
            wait(25)
            signal("unplug")
            say("★ \(what)を外した")
            wait(17)
        }
        ask("回り込みを切る")
        for order in ["出力先だけ替える", "元に戻す", "イヤホンに替える", "元に戻す"] {
            ask(order)
            say("★ 音声装置: \(order)")
            wait(20)
            signal("describe")
            describe(order)
        }
        try end()
    }

    /// カメラの許可を断った後の直し方、前後の切り替え、向き。
    func testCamera() throws {
        try signIn()
        try tap("label BEGINSWITH 'Broadcast'", "配信する")
        answer(["Don\u{2019}t Allow", "Don't Allow"])
        if find("label BEGINSWITH 'The camera or microphone is not available'").waitForExistence(timeout: 15) {
            describe("許可しなかったとき")
            try tap("label == 'Open device settings'", "端末の設定を開く")
            allowInSettings()
            say("設定を変えた後のアプリの状態: \(state)")
            try signIn()
            try tap("label BEGINSWITH 'Broadcast'", "配信する")
        } else {
            describe("許可しなかったのに、使えないと表示されない")
        }
        allow()
        wait(3)
        describe("背面カメラの確認画面")
        try tap("label == 'Switch camera'", "カメラを切り替える")
        wait(4)
        describe("前面カメラの確認画面")
        try tap("label == 'Switch camera'", "カメラを切り替える")
        wait(4)
        describe("背面に戻した確認画面")
        try tap("label == 'Switch camera'", "カメラを切り替える")
        try tap("label == 'Start broadcast'", "切り替えてすぐに、前面カメラで配信を始める")
        try begin()

        let turns: [(UIDeviceOrientation, String)] = [
            (.landscapeLeft, "左に倒した"), (.landscapeRight, "右に倒した"), (.portrait, "縦に戻した"),
        ]
        for (orientation, what) in turns {
            XCUIDevice.shared.orientation = orientation
            say("★ \(what)")
            wait(8)
            describe(what)
        }
        try tap("label == 'Switch camera'", "カメラを切り替える")
        say("★ 背面カメラにした")
        wait(8)
        describe("背面カメラ")
        for (orientation, what) in turns {
            XCUIDevice.shared.orientation = orientation
            say("★ 背面カメラで、\(what)")
            wait(8)
        }
        try tap("label == 'Switch camera'", "カメラを切り替える")
        say("★ 前面カメラに戻した")
        wait(8)
        try end()
    }

    // MARK: - 通話

    private func signIn() throws {
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        for (name, value) in settings where name.hasPrefix("APP_") {
            app.launchEnvironment[String(name.dropFirst(4))] = value
        }
        app.launch()
        say("★ アプリを開いた")
        if find("label BEGINSWITH 'Watch'").waitForExistence(timeout: 10) { return } // 前の試験でサインイン済み
        try type("label BEGINSWITH 'Your name'", "iPhone")
        try type("label BEGINSWITH 'Access code'", "dev-code\n")
        if !find("label BEGINSWITH 'Watch'").waitForExistence(timeout: 10) {
            try tap("label == 'Sign in'", "サインイン")
            _ = find("label BEGINSWITH 'Watch'").waitForExistence(timeout: 20)
        }
        picture("home")
    }

    private func startWatching() throws {
        try signIn()
        try tap("label BEGINSWITH 'Watch'", "見る")
        try tap("label CONTAINS 'Open'", "一覧の配信")
        try begin()
    }

    private func startBroadcast() throws {
        try signIn()
        try tap("label BEGINSWITH 'Broadcast'", "配信する")
        allow()
        picture("preview")
        try tap("label == 'Start broadcast'", "配信を始める")
        try begin()
    }

    private func begin() throws {
        allow()
        guard find("label CONTAINS 'Test translation'").waitForExistence(timeout: 40) else {
            describe("翻訳が始まらない")
            throw NSError(domain: "翻訳が始まらない", code: 1)
        }
        say("★ 通話が始まった")
        wait(20)
        signal("describe")
        describe("通話中")
    }

    private func end() throws {
        try tap("label == 'End'", "終了")
        if find("label BEGINSWITH 'End the broadcast'").waitForExistence(timeout: 3) {
            let buttons = app.buttons.matching(NSPredicate(format: "label == 'End'")).allElementsBoundByIndex
            if let confirm = buttons.last { press(confirm) }
        }
        _ = find("label BEGINSWITH 'Call ended'").waitForExistence(timeout: 15)
        describe("終わった後")
    }

    private func leave(_ what: String, for away: Int, by go: () -> Void, back: () -> Void) {
        go()
        say("★ \(what)")
        for second in stride(from: 5, through: away, by: 5) {
            sleep(5)
            if second % (away > 60 ? 30 : 15) == 0 { say("アプリの状態: \(state)") }
            if second == 10 { picture(what) }
        }
        back()
        app.activate()
        say("★ アプリに戻った")
        wait(12)
        describe("戻った後")
    }

    private func lock() {
        _ = XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
    }

    private func unlock() {
        XCUIDevice.shared.press(.home)
        sleep(2)
        home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
            .press(forDuration: 0.1, thenDragTo: home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
        sleep(2)
    }

    private var state: String {
        switch app.state {
        case .runningForeground: return "表示中"
        case .runningBackground: return "裏で動いている"
        case .runningBackgroundSuspended: return "裏で止められた"
        case .notRunning: return "終了した"
        default: return "不明"
        }
    }

    // MARK: - 出来事

    /// アプリに差し込んだ部品（probe.m）に、出来事を起こさせる。
    private func signal(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName("assist.\(name)" as CFString), nil, nil, true)
    }

    /// Macの側での操作を、host.py に頼む。
    private func ask(_ order: String) {
        say("頼む: \(order)")
        sleep(2)
    }

    /// この試験のアプリが、音楽のアプリのように、ほかの音を止めて鳴らす。
    private func playElsewhere() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback)
            try session.setActive(true)
            let player = try AVAudioPlayer(data: tone(seconds: 5))
            say("★ ほかのアプリが音を出した: \(player.play() ? "成功" : "失敗")")
            sleep(6)
            player.stop()
            try session.setActive(false, options: .notifyOthersOnDeactivation)
            say("★ ほかのアプリの音が終わった")
        } catch {
            say("ほかのアプリの音を出せない: \(error.localizedDescription)")
        }
    }

    /// 小さな音の入ったWAV。
    private func tone(seconds: Int) -> Data {
        let rate = 8000, count = rate * seconds
        var data = Data()
        func text(_ value: String) { data.append(Data(value.utf8)) }
        func long(_ value: Int) { data.append(contentsOf: (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        func short(_ value: Int) { data.append(contentsOf: (0..<2).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        text("RIFF"); long(36 + count * 2); text("WAVEfmt "); long(16)
        short(1); short(1); long(rate); long(rate * 2); short(2); short(16)
        text("data"); long(count * 2)
        for i in 0..<count { short(i / 8 % 2 == 0 ? 300 : -300) }
        return data
    }

    // MARK: - 許可

    /// カメラやマイクの確認が出たら、文面を記録して許可する。
    private func allow() {
        for _ in 0..<10 {
            if answer(["Allow", "OK", "Allow While Using App"]) { continue }
            if find("label CONTAINS 'Test translation'").exists || find("label == 'Start broadcast'").exists { return }
        }
    }

    @discardableResult
    private func answer(_ choices: [String]) -> Bool {
        let alert = home.alerts.firstMatch
        guard alert.waitForExistence(timeout: 1.5) else { return false }
        say("確認: " + alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " / "))
        picture("permission")
        for label in choices where alert.buttons[label].exists {
            alert.buttons[label].tap()
            say("答えた: \(label)")
            return true
        }
        say("選べるボタン: " + alert.buttons.allElementsBoundByIndex.map(\.label).joined(separator: " / "))
        return true
    }

    /// 端末の設定で、カメラとマイクを許可する。
    private func allowInSettings() {
        let preferences = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        if !preferences.switches["Camera"].waitForExistence(timeout: 5) {
            say("アプリの設定ではなく、設定の一番上の画面が開いた")
            for name in ["Apps", "Remote Assist"] {
                let row = preferences.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch
                for _ in 0..<8 where !(row.exists && row.isHittable) { preferences.swipeUp() }
                row.tap()
                sleep(2)
            }
        }
        for name in ["Camera", "Microphone"] {
            let row = preferences.switches[name]
            guard row.waitForExistence(timeout: 10) else {
                say("設定に \(name) がない")
                continue
            }
            guard isOff(row) else { continue }
            let knob = row.switches.firstMatch
            (knob.exists ? knob : row).tap()
            sleep(1)
            if row.exists, isOff(row) {
                row.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
                sleep(1)
            }
            say("設定の \(name): \(!row.exists ? "閉じた" : isOff(row) ? "切" : "入")")
        }
        picture("settings")
    }

    private func isOff(_ row: XCUIElement) -> Bool { row.value as? String == "0" }

    // MARK: - 操作

    private func find(_ format: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: format)).firstMatch
    }

    private func press(_ element: XCUIElement) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    private func tap(_ format: String, _ what: String) throws {
        let element = find(format)
        guard element.waitForExistence(timeout: 30) else {
            describe("\(what)が見つからない")
            throw NSError(domain: "\(what)が見つからない", code: 1)
        }
        press(element)
        say("押した: \(what)")
    }

    private func type(_ format: String, _ text: String) throws {
        try tap(format, "入力欄")
        sleep(1)
        app.typeText(text)
    }

    // MARK: - 記録

    private func wait(_ seconds: Int) { sleep(UInt32(seconds)) }

    private func say(_ text: String) {
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.timeZone = TimeZone(identifier: "UTC")
        time.dateFormat = "HH:mm:ss"
        let line = "\(time.string(from: Date())) \(text)\n"
        print(line, terminator: "")
        guard let data = line.data(using: .utf8) else { return }
        let file = folder.appendingPathComponent("\(scenario)-steps.log")
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: file)
        }
    }

    private func describe(_ title: String) {
        // 1つずつ読むと、途中で字幕が変わって失敗することがあるので、まとめて写し取る
        let all = (try? app.snapshot()).map { labels($0) } ?? []
        var seen: Set<String> = [""]
        say("画面（\(title)）: " + all.filter { seen.insert($0).inserted }.joined(separator: " | ")
            .replacingOccurrences(of: "\n", with: " "))
        picture(title)
    }

    private func labels(_ element: any XCUIElementSnapshot) -> [String] {
        [element.label] + element.children.flatMap { labels($0) }
    }

    private var pictures = 0

    private func picture(_ title: String) {
        pictures += 1
        let file = folder.appendingPathComponent("\(scenario)-\(pictures)-\(title).png")
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: file)
    }
}

import XCTest

/// シミュレーターに入っているアプリを操作し、通話中にアプリを離れても続くかを見る。
///
/// 映像と音声の量は、相手役（peer.py）と音声の測定（audio.py）が、同じ時刻で記録する。
@MainActor
final class CallTests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.example.remoteAssist")
    private let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let settings = ProcessInfo.processInfo.environment
    private lazy var scenario = settings["SCENARIO"] ?? "test"
    private lazy var folder = URL(fileURLWithPath: settings["OUTPUT"] ?? NSTemporaryDirectory())
    private lazy var away = Int(settings["AWAY"] ?? "") ?? 60

    override func setUp() async throws { continueAfterFailure = false }

    func testWatch() throws {
        try signIn()
        try tap("label BEGINSWITH 'Watch'", "見る")
        try tap("label CONTAINS 'Open'", "一覧の配信")
        try talk()
    }

    func testBroadcast() throws {
        try signIn()
        try tap("label BEGINSWITH 'Broadcast'", "配信する")
        allow()
        picture("preview")
        try tap("label == 'Start broadcast'", "配信を始める")
        try talk()
    }

    // MARK: - 操作

    private func signIn() throws {
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if let library = settings["INSERT"] { app.launchEnvironment["DYLD_INSERT_LIBRARIES"] = library }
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

    private func talk() throws {
        allow()
        guard find("label CONTAINS 'Test translation'").waitForExistence(timeout: 40) else {
            describe("翻訳が始まらない")
            return XCTFail("翻訳が始まらない")
        }
        say("★ 通話が始まった")
        wait(20)
        describe("通話中")
        leave("ホームに戻った", by: { XCUIDevice.shared.press(.home) }, back: {})
        if settings["LOCK"] == "1" {
            leave("画面を閉じた", by: { _ = XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton")) }, back: {
                XCUIDevice.shared.press(.home)
                sleep(2)
                home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
                    .press(forDuration: 0.1, thenDragTo: home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
                sleep(2)
            })
        }
        try tap("label == 'End'", "終了")
        if find("label BEGINSWITH 'End the broadcast'").waitForExistence(timeout: 3) {
            let buttons = app.buttons.matching(NSPredicate(format: "label == 'End'")).allElementsBoundByIndex
            if let confirm = buttons.last { press(confirm) }
        }
        _ = find("label BEGINSWITH 'Call ended'").waitForExistence(timeout: 15)
        describe("終わった後")
    }

    private func leave(_ what: String, by go: () -> Void, back: () -> Void) {
        go()
        say("★ \(what)")
        for second in stride(from: 5, through: away, by: 5) {
            sleep(5)
            if second % 15 == 0 { say("アプリの状態: \(state)") }
            if second == 10 { picture(what) }
        }
        back()
        app.activate()
        say("★ アプリに戻った")
        wait(12)
        describe("戻った後")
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

    /// カメラやマイクの確認が出たら、文面を記録して許可する。
    private func allow() {
        for _ in 0..<10 {
            let alert = home.alerts.firstMatch
            if alert.waitForExistence(timeout: 1.5) {
                say("確認: " + alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " / "))
                picture("permission")
                for label in ["Allow", "OK", "Allow While Using App"] where alert.buttons[label].exists {
                    alert.buttons[label].tap()
                    break
                }
            } else if find("label CONTAINS 'Test translation'").exists || find("label == 'Start broadcast'").exists {
                return
            }
        }
    }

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

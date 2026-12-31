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
        ask("相手がAIに聞く")
        expect("label CONTAINS 'sent a picture to the AI'", shown: true)
        describe("相手がAIに画像を送った後")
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
        expect(myHold, shown: true)
        wait(8)
        describe("電話の間")
        signal("call.end")
        say("★ 電話を断った")
        expect(myHold, shown: false)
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
        expect(myHold, shown: false)
        wait(10)
        describe("裏で電話を受けた後")

        // 電話の間は音声が使えないので、裏のアプリはOSに止められる
        answerCall(for: 30)
        XCTAssertTrue(find("label CONTAINS 'Test translation'").exists, "通話に戻らない")
        answerCall(for: 120)
        XCTAssertTrue(find("label BEGINSWITH 'The broadcast has ended'").exists, "配信が終わったと分からない")
        try tap("label == 'Back'", "戻る")
        wait(3)
        describe("戻った後")
    }

    /// まれに起きる失敗を見つけるため、回数を増やす。
    func testRecalls() throws { try recall(times: 30) }

    /// 裏にいる間に、短い電話がくり返しかかってくる。毎回、アプリに戻らなくても音声が戻るかを見る。
    func testRecall() throws { try recall(times: 8) }

    /// 同じことを、わざとMacを忙しくして見る。裏のアプリは優先度が下がるので、CPUの順番が回りにくい。
    func testBusy() throws { try recall(times: 8, busy: true) }

    private func recall(times: Int, busy: Bool = false) throws {
        try startBroadcast()
        XCUIDevice.shared.press(.home)
        say("★ ホームに戻った")
        wait(5)
        if busy { ask("Macを忙しくする") }
        for time in 1...times {
            signal("call.begin")
            say("★ \(time)回目の電話がかかってきた（アプリは裏）")
            wait(7)
            signal("call.end")
            say("★ \(time)回目の電話が切れた（アプリは裏のまま）")
            // 戻らなければ通話から抜けるので、その後をくり返しても何も分からない
            if ask("電話の後、音声が戻るかを見る").contains("戻らない") {
                return XCTFail("\(time)回目の電話の後、音声が戻らなかった")
            }
            wait(15)
            if app.state == .notRunning { return XCTFail("アプリが終了した") }
        }
        signal("call.begin")
        say("★ \(times + 1)回目の電話がかかってきた（アプリは裏）")
        wait(7)
        signal("call.end.slow")
        say("★ \(times + 1)回目の電話が切れた（アプリは裏のまま、音声装置が戻るのに15秒かかる）")
        ask("電話の後、遅れて音声が戻るかを見る")
        if busy { ask("Macを休ませる") }
        wait(10)
        app.activate()
        say("★ アプリに戻った")
        expect(myHold, shown: false)
        try end()
    }

    /// 通話中に、下のボタンと画面の中ほどを何度も押す。届いたか、取り消されたかは、アプリの記録（指が…）で数える。
    func testTaps() throws {
        try startWatching()
        for time in 1...80 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
                .withOffset(time % 2 == 0 ? CGVector(dx: 201, dy: 350) : CGVector(dx: 60, dy: 787)).tap()
            sleep(1)
        }
        describe("80回押した後")
        try end()
    }

    private func answerCall(for seconds: Int) {
        signal("call.begin")
        XCUIDevice.shared.press(.home)
        say("★ 電話に出た")
        wait(5)
        ask("アプリを止める")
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

    private let myHold = "label CONTAINS 'The other person can see this'"
    private let peerHold = "label CONTAINS 'The other person is on hold'"

    /// 見る側で、相手が保留になったときと、自分が保留になったときの表示。
    func testHold() throws {
        try startWatching()

        ask("相手を保留にする")
        expect(peerHold, shown: true)
        wait(35) // 知らせが途絶えたとみなす30秒より長い
        expect(peerHold, shown: true)
        describe("相手が保留中")
        ask("相手の保留を終える")
        expect(peerHold, shown: false)
        wait(10)
        describe("相手の保留が終わった後")

        signal("call.begin")
        say("★ 見る側に、電話がかかってきた")
        expect(myHold, shown: true)
        wait(10)
        describe("自分が保留中")
        signal("call.end")
        say("★ 電話を断った")
        expect(myHold, shown: false)
        wait(18)
        describe("自分の保留が終わった後")

        // 電話が終わったことを、OSが知らせないことがある
        signal("call.begin")
        say("★ 電話がかかってきた（終わりは知らされない）")
        expect(myHold, shown: true)
        XCUIDevice.shared.press(.home)
        wait(8)
        app.activate()
        say("★ アプリに戻った")
        expect(myHold, shown: false)
        wait(24)
        describe("終わりを知らされずに戻った後")
        try end()
    }

    /// 見る側で、映像の1枚についてAIに聞く。相手が保留の間は使えない。終わった後は、履歴に要約が出る。
    func testAsk() throws {
        try startWatching()
        try askAI()

        ask("相手を保留にする")
        wait(3)
        try tap("label == 'Capture again'", "保留中に撮り直す")
        expect("label BEGINSWITH 'Could not capture the video'", shown: true)
        expect(answered, shown: true)
        describe("保留中に撮り直した")
        try tap("label == 'Close'", "質問の画面を閉じる")
        expect(peerHold, shown: true)
        expect("label == 'Ask AI'", shown: false)
        describe("保留中の通話の画面")
        ask("相手の保留を終える")
        expect("label == 'Ask AI'", shown: true)
        wait(3)
        try askAI()
        try tap("label == 'Close'", "質問の画面を閉じる")
        try end()

        wait(45) // 要約は、終わって30〜40秒後に作り始める
        try tap("label == 'Back'", "一覧に戻る")
        wait(2)
        try tap("label == 'Back'", "最初の画面に戻る")
        try tap("label == 'History'", "履歴")
        try tap("label CONTAINS 'Worker'", "履歴の通話")
        expect("label CONTAINS 'Call summary'", shown: true)
        describe("履歴の要約")
    }

    private let answered = "label CONTAINS 'AI answer, for reference'"

    private func askAI() throws {
        try tap("label == 'Ask AI'", "AIに聞く")
        let question = find("label == 'Read the gauge'")
        let failure = find("label BEGINSWITH 'Could not capture the video'")
        var limit = Date().addingTimeInterval(20), failures = 0
        while !(question.exists && question.isEnabled) {
            if failure.exists, failures < 3 {
                failures += 1
                describe("映像を取り込めない（\(failures)回目）")
                try tap("label == 'Capture again'", "撮り直す")
                limit = Date().addingTimeInterval(20)
            }
            guard Date() < limit else {
                describe("映像を取り込めない")
                throw NSError(domain: "映像を取り込めない", code: 1)
            }
            usleep(300_000)
        }
        describe("映像を取り込んだ")
        try tap("label == 'Read the gauge'", "質問")
        expect(answered, shown: true)
        wait(3)
        describe("AIの答え")
    }

    /// 通話をせずに、写真を撮ってAIに聞く。
    func testAlone() throws {
        try signIn()
        try openCamera()
        wait(4)
        describe("撮る前")
        XCUIDevice.shared.press(.home)
        say("★ ホームに戻った")
        wait(5)
        app.activate()
        say("★ アプリに戻った")
        wait(5)
        describe("ホームから戻った後")
        try tap("label == 'Take photo'", "撮影する")
        try tap("label == 'Read the gauge'", "質問")
        expect(answered, shown: true)
        wait(3)
        describe("1人で聞いた答え")
        try tap("label == 'Capture again'", "撮り直す")
        wait(3)
        try tap("label == 'Back'", "撮り直すのをやめる")
        expect(answered, shown: true)
        describe("前の答えに戻った")
        try tap("label == 'Close'", "質問の画面を閉じる")
        expect("label BEGINSWITH 'Broadcast'", shown: true)
    }

    /// 写真について声で聞き、答えの読み上げを鳴らす。マイクには、8秒のうち1秒だけ声の代わりの音が入る。
    func testVoice() throws {
        try signIn()
        try openCamera()
        try tap("label == 'Take photo'", "撮影する")
        try tap("label == 'Ask by voice'", "声で聞く")
        answer(["Allow", "OK"])
        guard find("label BEGINSWITH 'Speak now'").waitForExistence(timeout: 20) else {
            describe("録り始めない")
            throw NSError(domain: "録り始めない", code: 1)
        }
        describe("話している間")
        wait(9)
        try tap("label == 'Press when you finish'", "話し終える")
        // 声が入っていなければ、出ない。Macが混むと、サーバーの返事に20秒かかることがある
        expect("label CONTAINS 'This is a test transcript'", shown: true, seconds: 40)
        expect("label == 'Hear the answer again'", shown: true) // 読み上げが終わると出る
        expect("label BEGINSWITH 'Could not read the answer aloud'", shown: false)
        describe("声で聞いた答え")
        try tap("label == 'Hear the answer again'", "もう一度聞く")
        wait(8)
        expect("label == 'Hear the answer again'", shown: true)
        expect("label BEGINSWITH 'Could not read the answer aloud'", shown: false)

        try tap("label == 'Ask by voice'", "もう一度、声で聞く")
        expect("label BEGINSWITH 'Speak now'", shown: true)
        XCUIDevice.shared.press(.home)
        say("★ 話している間に、ホームに戻った")
        wait(6)
        app.activate()
        expect("label == 'Ask by voice'", shown: true)
        describe("戻った後")
        try tap("label == 'Close'", "質問の画面を閉じる")
        expect("label BEGINSWITH 'Broadcast'", shown: true)
    }

    /// 通話中と、1人で聞くときに、サーバーから返事が来なくなる。
    func testOffline() throws {
        let offline = "label BEGINSWITH 'You\u{2019}re offline'", waiting = "label CONTAINS 'Waiting for a connection'"
        try startWatching()
        for round in 1...2 {
            ask("サーバーを止める")
            say("★ 返事が来なくなった（\(round)回目）")
            expect(offline, shown: true, seconds: 25)
            expect("label BEGINSWITH 'The video is frozen'", shown: true)
            wait(8)
            describe("圏外の通話")
            ask("サーバーを動かす")
            say("★ 返事が来るようになった（\(round)回目）")
            expect(offline, shown: false, seconds: 40)
            expect("label BEGINSWITH 'Translating'", shown: true, seconds: 40)
            expect("label BEGINSWITH 'The video is frozen'", shown: false, seconds: 20)
            wait(30) // iPhoneの声は8秒に1回。訳の再生と重なる回は届かないので、何回か待つ
            describe("圏外から戻った後")
            signal("describe")
        }
        try end()

        try signIn()
        try openCamera()
        try tap("label == 'Take photo'", "撮影する")
        expect("label == 'Read the gauge'", shown: true)
        ask("サーバーを止める")
        try tap("label == 'Read the gauge'", "質問")
        expect(waiting, shown: true, seconds: 40)
        expect(offline, shown: true)
        describe("圏外で預かった質問")
        ask("サーバーを動かす")
        expect(waiting, shown: false, seconds: 40)
        expect("label CONTAINS 'これはテスト用の答えです'", shown: true, seconds: 20) // テスト用のAIは、いつも日本語で答える
        describe("戻った後に届いた答え")
        try tap("label == 'Close'", "質問の画面を閉じる")
        expect("label BEGINSWITH 'Broadcast'", shown: true)
    }

    /// 「AIに聞く」を開く。カメラの後に、マイクの許可も聞かれる。
    private func openCamera() throws {
        try tap("label BEGINSWITH 'Ask AI'", "AIに聞く")
        allow()
        expect("label == 'Take photo'", shown: true)
        // Macが重いと、マイクの許可の確認は、カメラの許可の10秒以上後に出ることがある
        let limit = Date().addingTimeInterval(60)
        while !find("label BEGINSWITH 'Just start talking'").exists && Date() < limit { answer(["Allow", "OK"]) }
        say("★ 試し始めた") // この後の失敗は、run.sh がやり直さない
    }

    /// 画面を開き、話すだけでAIに聞く。マイクには、頼んだときだけ、Macが読み上げた英語が1回入る。
    func testHands() throws {
        let waiting = "label BEGINSWITH 'Just start talking'", heard = "label CONTAINS 'This is a test transcript'"
        try place("quiet")
        try signIn()
        try openCamera()
        expect(waiting, shown: true)
        wait(10)
        expect(heard, shown: false) // 静かな間は、送らない
        for round in 1...2 {
            try place("talk")
            say("★ \(round)回目の言葉を、マイクに入れる")
            guard find("label BEGINSWITH 'Answering'").waitForExistence(timeout: 25) else {
                describe("話しても、答えが始まらない")
                throw NSError(domain: "話しても、答えが始まらない", code: 1)
            }
            say("○ 答え始めた")
            expect(heard, shown: true)
            expect(answered, shown: true)
            expect(waiting, shown: true) // 読み上げが終わると、また聞く
            expect("label BEGINSWITH 'Could not read the answer aloud'", shown: false)
            describe("\(round)回目の答え")
            wait(6)
            expect(waiting, shown: true) // 読み上げた声を、質問と間違えない
        }
        XCUIDevice.shared.press(.home)
        say("★ ホームに戻った")
        wait(6)
        app.activate()
        say("★ アプリに戻った")
        expect(waiting, shown: true)
        expect(answered, shown: true)
        try tap("label == 'Turn the microphone off'", "マイクを切る")
        expect("label BEGINSWITH 'The microphone is off'", shown: true)
        describe("マイクを切った後")
        try tap("label == 'Turn the microphone on'", "マイクを入れる")
        expect(waiting, shown: true)
        try tap("label == 'Back'", "戻る")
        expect("label BEGINSWITH 'Broadcast'", shown: true)
    }

    /// Macの側（audio.py）への合図のファイルを置く。
    private func place(_ name: String) throws {
        try Data().write(to: folder.appendingPathComponent(name))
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
            throw NSError(domain: "許可しなかったのに、使えないと表示されない", code: 1)
        }
        allow()
        say("★ 試し始めた")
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
        // 試験のMacが重いと、サーバーの返事が間に合わないことがある。人と同じように、もう一度押す
        for _ in 0..<4 where !find("label BEGINSWITH 'Watch'").waitForExistence(timeout: 15) {
            // 打った字が、入力欄に入っていないこともある
            if find("label CONTAINS 'Required'").exists { try type("label BEGINSWITH 'Your name'", "iPhone") }
            let button = find("label == 'Sign in'")
            if button.exists { press(button) }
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
        let ended = find("label BEGINSWITH 'Call ended'")
        for _ in 0..<3 {
            say("終了ボタンの位置: \(find("label == 'End'").frame)")
            try tap("label == 'End'", "終了")
            if find("label BEGINSWITH 'End the broadcast'").waitForExistence(timeout: 3) {
                let buttons = app.buttons.matching(NSPredicate(format: "label == 'End'")).allElementsBoundByIndex
                if let confirm = buttons.last { press(confirm) }
            }
            if ended.waitForExistence(timeout: 15) { return describe("終わった後") }
            describe("終了を押しても、終わらない")
            ask("アプリの中を調べる")
        }
        throw NSError(domain: "通話を終えられない", code: 1)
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

    /// Macの側での操作を、host.py に頼み、終わるまで待って、結果を返す。Macが重いと、20秒ほど遅れることがある。
    @discardableResult private func ask(_ order: String) -> String {
        orders += 1
        say("頼む: \(order)")
        sleep(2)
        let log = folder.appendingPathComponent("\(scenario)-host.log")
        for _ in 0..<40 {
            let done = (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n") ?? []
            if done.count >= orders { return String(done[orders - 1]) }
            sleep(1)
        }
        say("Macの側での操作が終わらない: \(order)")
        XCTFail("Macの側での操作が終わらない: \(order)") // 起きるはずのことが起きていないので、続けても確かめられない
        return ""
    }

    private var orders = 0

    // MARK: - 許可

    /// カメラやマイクの確認が出たら、文面を記録して許可する。
    private func allow() {
        for _ in 0..<10 {
            if answer(["Allow", "OK", "Allow While Using App"]) { continue }
            if find("label CONTAINS 'Test translation'").exists || find("label == 'Start broadcast'").exists
                || find("label == 'Take photo'").exists { return }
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

    /// 画面に出る、または消えるのを待つ。遅かったときは、かかった秒数も残す。
    private func expect(_ format: String, shown: Bool, seconds: Double = 10) {
        let element = find(format), what = shown ? "出た" : "消えた"
        let start = Date(), limit = start.addingTimeInterval(seconds)
        while element.exists != shown {
            guard Date() < limit else {
                describe("期待と違う")
                XCTFail("画面に「\(format)」が\(what)ことを確かめられない")
                return
            }
            usleep(300_000)
        }
        let took = Int(Date().timeIntervalSince(start))
        say("○ \(format) が\(what)\(took > 5 ? "（遅い \(took)秒）" : "")")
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
        say("画面の色: \(colors())")
    }

    /// 相手役の映像（上が緑、左が赤）が、画面に見えているか。
    private func colors() -> String {
        let (width, height) = (90, 195)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let image = XCUIScreen.main.screenshot().image.cgImage,
              let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return "分からない" }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var (green, red) = (0, 0)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let (r, g, b) = (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
            if g > max(r, b) + 60 { green += 1 }
            if r > max(g, b) + 100 { red += 1 }
        }
        return "緑 \(green * 100 / (width * height))% 赤 \(red * 100 / (width * height))%"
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

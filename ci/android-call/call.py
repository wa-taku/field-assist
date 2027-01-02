"""Androidの仮想端末に入れたアプリを操作し、通話中に起きることを試す。

電話は、仮想端末の機能で本当にかける。相手役は、iPhoneの試験と同じもの（ci/ios-call/peer.py）を使う。
GitHubのマシンでは仮想端末のマイクに音を入れられないので、声は、端末の録音が続いている（OSに止められていない）ことで確かめる。
使い方: call.py 記録を置くフォルダ [試す場面]
"""

import pathlib
import re
import signal
import subprocess
import sys
import time

import uiautomator2

APP = "com.example.remote_assist"
PEER = pathlib.Path(__file__).parents[1] / "ios-call" / "peer.py"
out = pathlib.Path(sys.argv[1])
scenes = sys.argv[2].split() if len(sys.argv) > 2 else ["broadcast", "watch", "alone", "voice", "offline"]
phone = uiautomator2.connect()
MY_HOLD = "The other person can see this"
PEER_HOLD = "The other person is on hold"
ANSWERED = "AI answer, for reference"
OFFLINE = r"^You\S+re offline"


missing = []  # 映像が届かなかったか、録音が止まっていた場面


class Failed(Exception):
    pass


def adb(*command):
    done = subprocess.run(["adb", *command], capture_output=True, text=True, timeout=60)
    return (done.stdout + done.stderr).strip()


def say(*words):
    print(time.strftime("%H:%M:%S", time.gmtime()), *words, flush=True)


def screen():
    """画面にある言葉と、その真ん中の位置、押せるか。"""
    found = []
    try:
        shown = phone.dump_hierarchy()
    except uiautomator2.exceptions.HTTPError:  # 端末の電波を切り替えると、画面を読む道具との接続も切れることがある
        time.sleep(2)
        shown = phone.dump_hierarchy()
    for node in re.findall(r"<node [^>]*>", shown):
        part = dict(re.findall(r'([\w-]+)="([^"]*)"', node))
        words = " ".join(filter(None, (part.get("text"), part.get("content-desc"), part.get("hint"))))
        if words:
            left, top, right, bottom = map(int, re.findall(r"\d+", part["bounds"]))
            words = words.replace("&#10;", " / ").replace("&#39;", "'").replace("&apos;", "'").replace("&amp;", "&")
            found.append((words, ((left + right) // 2, (top + bottom) // 2), part["enabled"] == "true"))
    return found


def describe(title):
    say(f"画面（{title}）:", " | ".join(words if on else f"{words}（押せない）" for words, _, on in screen()))
    phone.screenshot(str(out / f"{time.strftime('%H%M%S')}-{title}.png"))


def look(pattern):
    return next((item for item in screen() if re.search(pattern, item[0])), None)


def expect(pattern, shown=True, seconds=10):
    limit = time.time() + seconds
    while bool(look(pattern)) != shown:
        if time.time() > limit:
            describe("期待と違う")
            raise Failed(f"「{pattern}」が{'出ない' if shown else '消えない'}")
        time.sleep(0.3)
    say(f"○ 「{pattern}」が{'出た' if shown else '消えた'}")


def tap(pattern, seconds=30):
    limit = time.time() + seconds
    while not ((item := look(pattern)) and item[2]):
        if time.time() > limit:
            describe("見つからない")
            raise Failed(f"「{pattern}」を押せない")
        time.sleep(0.3)
    phone.click(*item[1])
    say(f"押した: {pattern}")
    time.sleep(1)


def write(pattern, text):
    tap(pattern)
    adb("shell", "input", "text", text)
    time.sleep(1)


def start_app():
    adb("shell", "am", "force-stop", APP)
    adb("shell", "am", "start", "-n", f"{APP}/.MainActivity")
    limit = time.time() + 60
    while time.time() < limit:
        if look("^Watch"):
            time.sleep(3)  # 開いた直後は、押しても届かないことがある
            return
        if look("Access code"):
            write("^Your name", "Android")
            write("^Access code", "dev-code")
            adb("shell", "input", "keyevent", "KEYCODE_ESCAPE")  # キーボードを閉じる
            time.sleep(1)
            tap("^Sign in$")
            expect("^Watch", seconds=20)
            return
        time.sleep(1)
    describe("アプリが始まらない")
    raise Failed("アプリが始まらない")


def recordings(since):
    """[since] の後に始まった（または続いている）、このアプリの録音の記録。"""
    after = time.strftime("%H:%M:%S", time.gmtime(since))
    found = re.findall(rf"^\S+ [\d:]+ rec (?:start|update) .*{APP}", adb("shell", "dumpsys", "audio"), re.M)
    return [x for x in found if x.split()[1] >= after]


def moving():
    """見る側で、相手の映像が動いているか。相手役の映像は、明るさが変わり続ける。"""
    shades = set()
    for _ in range(12):
        image = phone.screenshot()
        shades.add(image.convert("L").getpixel((image.width // 2, image.height * 3 // 10)))
    say(("○ 相手の映像が動いている" if len(shades) >= 6 else "× 相手の映像がほとんど動かない") + f"（12枚の画面で、明るさが{len(shades)}通り）")
    if len(shades) < 6:
        missing.append("watch")


class Peer:
    def __init__(self, role, scene):
        self.log = out / f"{scene}-peer.log"
        for order in ("hold", "ask"):
            (out / order).unlink(missing_ok=True)
        self.process = subprocess.Popen([sys.executable, str(PEER), role, str(out)],
                                        stdout=self.log.open("w"), stderr=subprocess.STDOUT)

    def lines(self, since=0.0):
        after = time.strftime("%H:%M:%S", time.gmtime(since))
        return [x for x in self.log.read_text().splitlines() if re.match(r"\d\d:\d\d:\d\d ", x) and x[:8] >= after]

    def wait_for(self, words, since, seconds=15):
        limit = time.time() + seconds
        while not (found := [x for x in self.lines(since) if words in x]):
            if time.time() > limit:
                raise Failed(f"相手に「{words}」が届かない")
            time.sleep(0.3)
        say("○ 相手の記録:", found[-1])

    def flowing(self, since, video=True, seconds=20):
        """相手に映像が届き、端末がマイクを録音しているか。アプリは、相手の訳を流す間だけ録音を止め、8秒ごとに始め直す。"""
        limit, frames, records = time.time() + seconds, [], []
        while time.time() < limit:
            time.sleep(1)
            seen = [re.search(r"映像 +([\d.]+)枚/秒", x) for x in self.lines(since)]
            frames = [float(m[1]) for m in seen if m][1:]  # 1行目には、前の分が混ざる
            records = recordings(since)
            if any("not silenced" in x for x in records) and (not video or (frames and frames[-1] > 3)):
                say(f"○ {f'映像 {frames[-1]}枚/秒が届き、' if video else ''}{records[0].split()[1]} からマイクを録音している")
                return
        # 続きの場面も確かめられるように、ここでは止めず、最後に失敗にする
        say("× 映像が届かないか、録音が止まっている:", frames, records)
        missing.append(self.log.stem)

    def close(self):
        self.process.kill()


def phone_state():
    """端末から見た、電話と音声の状態。保留が伝わらないとき、電話、OS、アプリのどこまで進んだかを分ける。"""
    calls = re.findall(r"mCallState=(\d)", adb("shell", "dumpsys", "telephony.registry"))  # 1は着信中、2は通話中
    audio = adb("shell", "dumpsys", "audio")
    modes = [x.strip() for x in audio.splitlines() if re.search(r"\bmode\b.*(MODE_|owner)|setMode\(|Audio mode", x, re.I)]
    telecom = [x.strip() for x in adb("shell", "dumpsys", "telecom").splitlines()
               if re.search(r"\[TC@|SET_(ACTIVE|RINGING|DISCONNECTED)|CallAudioMode|mForegroundCall", x)]
    say(f"電話の状態: {'・'.join(calls)} / 音声: {modes[:2] + modes[-6:]} / 電話の処理: {telecom[-6:]}")


def call(accept):
    adb("emu", "gsm", "call", "5551234")
    say("★ 電話がかかってきた")
    # 混んだ端末では、着信を受け付けるまで10秒近くかかる。その前に出ると、着信中のまま止まり、保留にならない
    limit = time.time() + 40
    while "MODE_RINGTONE" not in (re.findall(r"setMode\(\w+\)", adb("shell", "dumpsys", "audio")) or [""])[-1]:
        if time.time() > limit:
            raise Failed("端末が着信を受け付けない")
        time.sleep(0.5)
    time.sleep(3)
    if accept:
        adb("emu", "gsm", "accept", "5551234")
        say("★ 電話に出た")
        time.sleep(2)
        phone_state()


def hang_up():
    adb("emu", "gsm", "cancel", "5551234")
    say("★ 電話が切れた")


def back_to_app():
    adb("shell", "am", "start", "-n", f"{APP}/.MainActivity")
    say("★ アプリに戻った")
    time.sleep(2)


def broadcast(peer):
    start_app()
    tap("^Broadcast")
    tap("^Start broadcast$")
    expect("Test translation", seconds=60)
    peer.flowing(time.time())
    describe("通話中")

    (out / "ask").touch()
    expect("sent a picture to the AI")

    now = time.time()
    call(accept=False)
    hang_up()
    time.sleep(3)
    back_to_app()
    peer.flowing(time.time())
    describe("電話を断った後")

    now = time.time()
    call(accept=True)
    peer.wait_for("★ iPhoneが保留中", now)
    describe("電話の間")
    back_to_app()
    expect(MY_HOLD)
    describe("電話の間に、アプリに戻った")
    now = time.time()
    hang_up()
    peer.wait_for("★ iPhoneの保留が終わった", now)
    expect(MY_HOLD, shown=False)
    peer.flowing(time.time())

    adb("shell", "input", "keyevent", "KEYCODE_HOME")
    say("★ ホームに戻った")
    time.sleep(20)
    peer.flowing(time.time())
    back_to_app()

    adb("shell", "input", "keyevent", "KEYCODE_SLEEP")
    say("★ 画面を消した")
    time.sleep(75)  # OSが裏のアプリの録音を止める、1分より長い
    peer.flowing(time.time())
    adb("shell", "input", "keyevent", "KEYCODE_WAKEUP")
    adb("shell", "wm", "dismiss-keyguard")
    back_to_app()
    peer.flowing(time.time())
    describe("画面を消した後")

    adb("shell", "am", "start", "-a", "android.media.action.STILL_IMAGE_CAMERA")
    say("★ カメラのアプリを開いた")
    time.sleep(10)
    describe("カメラのアプリ")
    adb("shell", "input", "keyevent", "KEYCODE_HOME")
    back_to_app()
    peer.flowing(time.time(), seconds=30)
    describe("カメラのアプリから戻った後")

    tap("^End$")
    ends = [x for x in screen() if x[0] == "End"]
    phone.click(*ends[-1][1])
    expect("^Call ended", seconds=15)
    describe("終わった後")


def ask_ai():
    tap("^Ask AI$")
    tap("^Read the gauge$")
    expect(ANSWERED, seconds=20)
    time.sleep(2)
    describe("AIの答え")


def watch(peer):
    limit = time.time() + 60
    while not any("入った" in x for x in peer.lines()) and time.time() < limit:
        time.sleep(1)
    start_app()
    tap("^Watch")
    tap("Worker.*Open|Open")
    expect("Test translation", seconds=60)
    time.sleep(15)
    describe("通話中")
    moving()
    ask_ai()

    (out / "hold").touch()
    time.sleep(3)
    tap("^Capture again$")
    expect("^Could not capture the video")
    expect(ANSWERED)
    tap("^Close$")
    expect(PEER_HOLD)
    expect("^Ask AI$", shown=False)
    describe("相手が保留中")
    (out / "hold").unlink()
    expect("^Ask AI$")
    time.sleep(2)
    ask_ai()
    tap("^Close$")

    now = time.time()
    call(accept=True)
    peer.wait_for("★ iPhoneが保留中", now)
    back_to_app()
    expect(MY_HOLD)
    now = time.time()
    hang_up()
    peer.wait_for("★ iPhoneの保留が終わった", now)
    expect(MY_HOLD, shown=False)
    peer.flowing(time.time(), video=False)

    tap("^End$")
    expect("^Call ended", seconds=15)
    time.sleep(45)  # 要約は、終わって30〜40秒後に作り始める
    tap("^Back$")
    tap("^Back$")
    tap("^History$")
    tap("Worker")
    expect("Call summary", seconds=15)
    describe("履歴の要約")


def camera_users():
    """カメラを開いているアプリ。"""
    return re.findall(r"Client Package Name: ([\w.]+)", adb("shell", "dumpsys", "media.camera"))


def expect_camera(used, seconds=10):
    limit = time.time() + seconds
    while (APP in camera_users()) != used:
        if time.time() > limit:
            raise Failed(f"カメラを{'開いていない' if used else '放していない'}: {camera_users()}")
        time.sleep(0.5)
    say(f"○ カメラを{'開いている' if used else '放した'}")


def alone(_):
    """通話をせずに、写真を撮ってAIに聞く。"""
    start_app()
    tap("^Ask AI")
    expect("^Take photo$")
    expect_camera(True)
    # 開くとマイクも入り、話すだけで使える
    expect("^Just start talking", seconds=20)
    expect_mic(True)
    time.sleep(3)
    describe("撮る前")
    adb("shell", "input", "keyevent", "KEYCODE_HOME")
    say("★ ホームに戻った")
    expect_camera(False)
    expect_mic(False)
    back_to_app()
    expect_camera(True)
    expect("^Just start talking", seconds=20)
    expect_mic(True)
    time.sleep(3)
    describe("ホームから戻った後")
    tap("^Take photo$")
    expect_mic(False)
    tap("^Read the gauge$")
    expect(ANSWERED, seconds=20)
    expect_camera(False)
    describe("1人で聞いた答え")
    tap("^Capture again$")
    expect("^Take photo$")
    adb("shell", "input", "keyevent", "KEYCODE_BACK")
    say("★ 撮り直すのをやめた")
    expect(ANSWERED)
    expect_camera(False)
    tap("^Close$")
    expect("^Broadcast")


def expect_mic(used, seconds=10):
    """このアプリが、いま録音しているか。"""
    limit = time.time() + seconds
    while True:
        audio = adb("shell", "dumpsys", "audio")
        if bool(re.search(rf"active\? true\s+.*pack:{APP}", audio)) == used:
            break
        if time.time() > limit:
            print("\n".join(x for x in audio.splitlines() if "riid" in x or f"pack:{APP}" in x)[-3000:])
            raise Failed(f"マイクを{'開いていない' if used else '放していない'}")
        time.sleep(0.5)
    say(f"○ マイクを{'開いている' if used else '放した'}")


def loudness(since, name):
    """sinceの後にスピーカーへ出した音の大きさ（dB）。OSが残す記録で、無音の間は残らない。"""
    levels, inside = [], False
    for line in adb("shell", "dumpsys", "media.audio_flinger").splitlines():
        # 「時刻: [ 値 値 …」で始まり、続く音は「]」まで次の行に続く
        if start := re.match(r"\s*(\d\d-\d\d \d\d:\d\d:\d\d\.\d+): \[(.*)", line):
            inside, line = start[1] >= since, start[2]
            if inside:
                print(f"  {name}: {start[1]}から")
        if inside:
            values, end, _ = line.partition("]")
            levels += map(float, re.findall(r"-?\d+\.\d+", values))
            inside = not end
    return levels


def device_time():
    return adb("shell", "date", "+'%m-%d %H:%M:%S.%3N'")


def voice(_):
    """写真について声で聞き、答えの読み上げを鳴らす。"""
    start_app()
    tap("^Ask AI")
    expect("^Just start talking", seconds=20)
    tap("^Turn the microphone off$")
    expect("^The microphone is off", seconds=10)
    expect_mic(False)
    tap("^Take photo$")
    tap("^Ask by voice$")
    expect("^Speak now", seconds=15)
    expect_mic(True)
    describe("話している間")
    time.sleep(3)
    tap("^Press when you finish$")
    # この仮想端末のマイクには声を入れられないので、「聞き取れない」が正しい
    expect("^Could not hear you", seconds=15)
    expect_mic(False)
    describe("聞き取れなかった")

    tap("^Ask by voice$")
    expect("^Speak now", seconds=15)
    adb("shell", "input", "keyevent", "KEYCODE_HOME")
    say("★ 話している間に、ホームに戻った")
    expect_mic(False)
    back_to_app()
    expect("^Ask by voice$")

    tap("^Read the gauge$")
    expect(ANSWERED, seconds=20)
    # 読み上げが終わると、聞き直すボタンに替わる
    expect("^Hear the answer again$", seconds=20)
    expect("^Could not read the answer aloud", shown=False)
    time.sleep(2)
    since = device_time()
    tap("^Hear the answer again$")
    time.sleep(1)
    expect("^Hear the answer again$", seconds=20)
    expect("^Could not read the answer aloud", shown=False)
    time.sleep(2)
    spoken = loudness(since, "読み上げ")
    since = device_time()
    tap("^Stop reading answers aloud$")
    time.sleep(4)
    clicked = loudness(since, "効果音")
    say(f"音の記録: 読み上げ {len(spoken)}個、ボタンの効果音だけ {len(clicked)}個")
    if len(spoken) < 15 or len(clicked) >= 15:
        sound = re.compile(r"ExoPlayer|AudioTrack|AudioFlinger|MediaCodec|video_player|audio@|audio\.")
        print("\n".join([x for x in adb("shell", "logcat", "-d", "-v", "time").splitlines() if sound.search(x)][-120:]))
        raise Failed("読み上げの音が、スピーカーに出たことを確かめられない")
    say("○ 読み上げの音が、スピーカーに出た")
    describe("読み上げた後")
    tap("^Close$")
    expect("^Broadcast")


class Signal:
    """端末の電波。切ると、サーバーのどの部品からも返事が来なくなる。"""

    def __init__(self):
        self.relay = subprocess.Popen([sys.executable, str(pathlib.Path(__file__).with_name("relay.py")), "18000", "8000"])
        time.sleep(1)
        adb("reverse", "tcp:8000", "tcp:18000")
        self.cut_at = 0.0

    def cut(self):
        self.relay.send_signal(signal.SIGSTOP)
        self.cut_at = time.time()
        say("★ 電波が切れた", adb("shell", "cmd", "connectivity", "airplane-mode", "enable"))

    def heal(self, after=0):
        """切ってから [after] 秒たっていなければ、そこまで待って戻す。"""
        time.sleep(max(0, self.cut_at + after - time.time()))
        self.relay.send_signal(signal.SIGCONT)
        say("★ 電波が戻った", adb("shell", "cmd", "connectivity", "airplane-mode", "disable"))
        return time.time()

    def close(self):
        self.heal()
        adb("reverse", "tcp:8000", "tcp:8000")
        self.relay.kill()


def offline(peer):
    """自分の電波が切れて戻る、相手の電波が切れて戻る、圏外でAIに聞く。"""
    link = Signal()
    try:
        start_app()
        tap("^Broadcast")
        tap("^Start broadcast$")
        expect("Test translation", seconds=60)
        time.sleep(10)
        peer.flowing(time.time())

        link.cut()
        expect(OFFLINE, seconds=20)
        describe("圏外の通話")
        limit = time.time() + 10  # アプリは、一瞬の途切れで鳴らさないように、少し待ってから知らせる
        while APP not in adb("shell", "dumpsys", "vibrator_manager"):
            if time.time() > limit:
                raise Failed("切れたことを、振動で知らせていない")
            time.sleep(0.5)
        say("○ 切れたことを、振動で知らせた")
        back = link.heal(after=25)
        expect(OFFLINE, shown=False, seconds=30)
        expect("^Said while you were offline", seconds=15)
        describe("圏外から戻った後")
        peer.flowing(back, seconds=40)

        peer.process.send_signal(signal.SIGSTOP)
        say("★ 相手の電波が切れた")
        try:
            expect("^The other person is offline", seconds=30)
            describe("相手が圏外")
        finally:
            peer.process.send_signal(signal.SIGCONT)
        say("★ 相手の電波が戻った")
        expect("^The other person is offline", shown=False, seconds=30)
        peer.flowing(time.time(), seconds=40)

        start_app()
        tap("^Ask AI")
        tap("^Take photo$")
        expect("^Read the gauge$")
        link.cut()
        tap("^Read the gauge$")
        waiting = "Waiting for a connection"  # 答えの見出しと、1つの言葉にまとまっている
        expect(waiting, seconds=30)
        expect(OFFLINE)
        describe("圏外で預かった質問")
        link.heal(after=20)
        expect(waiting, shown=False, seconds=30)
        expect("これはテスト用の答えです", seconds=20)  # テスト用のAIは、いつも日本語で答える
        describe("戻った後に届いた答え")
        tap("^Close$")
        expect("^Broadcast")
    finally:
        link.close()


failed = []
for scene in scenes:
    say(f"== {scene}")
    # 1人で使う場面では、相手役は配信を待ち続けるだけになる
    peer = Peer("broadcast" if scene == "watch" else "watch", scene)
    try:
        {"broadcast": broadcast, "watch": watch, "alone": alone, "voice": voice, "offline": offline}[scene](peer)
        say(f"結果: {scene} " + ("映像か録音が止まった所があった" if missing else "成功"))
    except Exception as error:
        say(f"結果: {scene} 失敗 {type(error).__name__}: {error}")
        failed.append(scene)
        phone_state()
        print(adb("shell", "logcat", "-d", "-v", "time", "-s", "flutter:V")[-4000:])
        hang_up()
        try:
            describe("失敗したとき")
        except Exception as e:
            say("画面を記録できない:", e)
        print("\n".join(peer.lines()[-15:]))
        print(adb("shell", "logcat", "-d", "-t", "60", "*:E")[-4000:])
    finally:
        peer.close()
        print("--- 相手の記録（★だけ）")
        print("\n".join(x for x in peer.lines() if "★" in x), flush=True)
sys.exit(bool(failed or missing))

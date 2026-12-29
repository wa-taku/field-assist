#!/usr/bin/env bash
# iPhoneシミュレーターで通話し、アプリを離れても続くかを記録する。サーバーと音声装置は、先に用意しておく
# 使い方: run.sh Runner.app 記録を置くフォルダ
set -uo pipefail
app=$1 out=$2
cd "$(dirname "$0")"
id=com.example.remoteAssist

phone=$(xcrun simctl list devices available -j | jq -r '[.devices[][] | select(.name == "iPhone 17")] | last | .udid')
xcrun simctl bootstatus "$phone" -b >/dev/null
xcodegen generate --quiet
xcodebuild build-for-testing -quiet -project CallTests.xcodeproj -scheme CallTests \
  -destination "id=$phone" -derivedDataPath "$out/build" || exit 1

# 名前、アプリ、試験、相手の役、アプリを離れる秒数
scenario() {
  local name=$1 bundle=$2 test=$3 role=$4 away=$5
  echo "== $name"
  xcrun simctl terminate "$phone" $id 2>/dev/null
  xcrun simctl install "$phone" "$bundle"
  python peer.py "$role" >"$out/$name-peer.log" 2>&1 &
  local peer=$!
  xcrun simctl spawn "$phone" log stream --level debug --style compact \
    --predicate 'process == "Runner"' >"$out/$name-app.log" 2>&1 &
  local log=$!
  # 固まったときに、どこで待っているかを残す
  (
    for _ in $(seq 120); do grep -q "plain audio unit" "$out/$name-app.log" && break; sleep 1; done
    sleep 4
    sample "$(pgrep -x Runner | tail -1)" 1 -mayDie -file "$out/$name-threads.log" >/dev/null 2>&1
  ) &
  sleep 3
  TEST_RUNNER_SHORT=${short:-0} TEST_RUNNER_SCENARIO=$name TEST_RUNNER_AWAY=$away TEST_RUNNER_OUTPUT=$out TEST_RUNNER_INSERT=$out/plain_audio.dylib \
    xcodebuild test-without-building -project CallTests.xcodeproj -scheme CallTests -destination "id=$phone" \
    -derivedDataPath "$out/build" -only-testing "CallTests/CallTests/$test" >"$out/$name-test.log" 2>&1
  echo "結果: $(grep -oE "TEST EXECUTE (SUCCEEDED|FAILED)" "$out/$name-test.log")"
  sleep 4
  kill $peer $log 2>/dev/null
  # 操作、相手に届いた量、スピーカーから出た音を、時刻の順に並べる
  {
    sed 's/^\([0-9:]*\) /\1 [操作] /' "$out/$name-steps.log"
    grep -v libwebrtc "$out/$name-peer.log" | grep -E "^[0-9:]{8}" | sed 's/^\([0-9:]*\) /\1 [相手] /'
    first=$(head -1 "$out/$name-steps.log" | cut -d' ' -f1)
    awk -v first="${first:-99}" '$1 >= first' "$out/audio.log" | sed 's/^\([0-9:]*\) /\1 [音] /'
  } | sort -s -k1,1 | tee "$out/$name.txt"
  grep -E "error:|Traceback|Error" "$out/$name-test.log" "$out/$name-peer.log" | cut -c1-300 | head -10
  ls ~/Library/Logs/DiagnosticReports 2>/dev/null | grep -i runner
}

xcrun --sdk iphonesimulator clang -dynamiclib -target arm64-apple-ios15.0-simulator -framework AudioToolbox \
  plain_audio.c -o "$out/plain_audio.dylib" || exit 1
# 音声装置の組み合わせを、短い通話で確かめて選ぶ
for sound in keyboard keyboard-audio lock-sounds; do
  xcrun simctl spawn "$phone" defaults write com.apple.preferences.sounds $sound -bool false
done
listener=
trap 'kill $listener 2>/dev/null' EXIT
chosen=
number=0
for pair in "BlackHole 2ch:BlackHole 16ch" "BlackHole 16ch:BlackHole 2ch" "BlackHole 2ch:BlackHole 2ch"; do
  number=$((number + 1)) mic=${pair%:*} speaker=${pair#*:}
  SwitchAudioSource -t input -s "$mic"
  SwitchAudioSource -t output -s "$speaker"
  kill $listener 2>/dev/null
  : >"$out/audio.log"
  python -u audio.py "$mic" "$speaker" >>"$out/audio.log" 2>&1 &
  listener=$!
  sleep 2
  python -c 'import sys, numpy as np, sounddevice as sd
d = next(i for i, d in enumerate(sd.query_devices()) if sys.argv[1] in d["name"])
sd.play(0.3 * np.sin(2 * np.pi * 440 * np.arange(48000 * 3) / 48000), 48000, device=d, blocking=True)' "$speaker"
  sleep 2
  echo "Macだけで鳴らして測った音: $(tail -2 "$out/audio.log" | tr '\n' ' ')"
  short=1 scenario "try$number" "$app" testWatch broadcast 0
  if grep -q "通話が始まった" "$out/try$number-steps.log"; then
    chosen=$pair
    break
  fi
done
log show --last 6m --info --predicate 'subsystem == "com.apple.TCC" AND eventMessage CONTAINS "Microphone"' 2>/dev/null |
  grep -iE "sim|runner|python|coreaudio" | cut -c1-330 | tail -12
echo "使う組み合わせ: ${chosen:-なし}"
[ -n "$chosen" ] || exit 1

scenario watch "$app" testWatch broadcast 60
scenario broadcast "$app" testBroadcast watch 60

# 比較：裏で音声を続ける指定（UIBackgroundModes）を外したアプリ
rm -rf "$out/without" && mkdir "$out/without" && cp -R "$app" "$out/without/"
/usr/libexec/PlistBuddy -c "Delete :UIBackgroundModes" "$out/without/Runner.app/Info.plist"
codesign --force --sign - --preserve-metadata=entitlements "$out/without/Runner.app"
scenario without "$out/without/Runner.app" testWatch broadcast 45

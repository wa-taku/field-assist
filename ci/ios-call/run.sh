#!/usr/bin/env bash
# iPhoneシミュレーターで通話し、アプリを離れても続くかを記録する。サーバーと音声装置は、先に用意しておく
# 使い方: run.sh Runner.app 記録を置くフォルダ [試す場面]
set -uo pipefail
app=$1 out=$2 scenes=${3:-watch broadcast without}
cd "$(dirname "$0")"
id=com.example.remoteAssist

phone=$(xcrun simctl list devices available -j | jq -r '[.devices[][] | select(.name == "iPhone 17")] | last | .udid')
xcrun simctl bootstatus "$phone" -b >/dev/null
xcodegen generate --quiet
xcodebuild build-for-testing -quiet -project CallTests.xcodeproj -scheme CallTests \
  -destination "id=$phone" -derivedDataPath "$out/build" || exit 1

# 名前、アプリ、試験、相手の役、アプリを離れる秒数
scenario() {
  local name=$1 bundle=$2 test=$3 role=$4 away=$5 lock=$6
  rm -f "$out/$name-steps.log"
  echo "== $name"
  xcrun simctl terminate "$phone" $id 2>/dev/null
  xcrun simctl install "$phone" "$bundle"
  python peer.py "$role" >"$out/$name-peer.log" 2>&1 &
  local peer=$!
  xcrun simctl spawn "$phone" log stream --level debug --style compact \
    --predicate 'process == "Runner" OR (process == "runningboardd" AND eventMessage CONTAINS "remoteAssist")' >"$out/$name-app.log" 2>&1 &
  local log=$!
  sleep 3
  TEST_RUNNER_LOCK=$lock TEST_RUNNER_SCENARIO=$name TEST_RUNNER_AWAY=$away TEST_RUNNER_OUTPUT=$out TEST_RUNNER_INSERT=$out/plain_audio.dylib \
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
# 通話の始まりで固まったときだけ、2回までやり直す
try() {
  local _
  for _ in 1 2 3; do
    scenario "$@"
    grep -q "TEST EXECUTE SUCCEEDED" "$out/$1-test.log" && return
    grep -qE "通話が始まった|見つからない" "$out/$1-steps.log" && break
  done
  failed=1
}

failed=0
: >"$out/audio.log"
python -u audio.py >>"$out/audio.log" 2>&1 &
trap 'kill $! 2>/dev/null' EXIT

for scene in $scenes; do
  case $scene in
    watch) try watch "$app" testWatch broadcast 45 1 ;;
    broadcast) try broadcast "$app" testBroadcast watch 45 1 ;;
    without) # 比較：裏で音声を続ける指定（UIBackgroundModes）を外したアプリ
      rm -rf "$out/without" && mkdir "$out/without" && cp -R "$app" "$out/without/"
      /usr/libexec/PlistBuddy -c "Delete :UIBackgroundModes" "$out/without/Runner.app/Info.plist"
      codesign --force --sign - --preserve-metadata=entitlements "$out/without/Runner.app"
      try without "$out/without/Runner.app" testWatch broadcast 45 0
      echo "入れたアプリの UIBackgroundModes: $(/usr/libexec/PlistBuddy -c "Print :UIBackgroundModes" \
        "$(xcrun simctl get_app_container "$phone" $id)/Info.plist" 2>&1 | tr '\n' ' ')" ;;
  esac
done
exit $failed

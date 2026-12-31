#!/usr/bin/env bash
# iPhoneシミュレーターで通話し、アプリを離れたとき、着信、イヤホン、カメラの切り替えなどを記録する
# サーバーと音声装置は、先に用意しておく
# 使い方: run.sh Runner.app 記録を置くフォルダ [試す場面]
set -uo pipefail
app=$1 out=$2 scenes=${3:-camera phone recall hold ask alone voice offline headset watch broadcast long}
cd "$(dirname "$0")"
id=com.example.remoteAssist

phone=$(xcrun simctl list devices available -j | jq -r '[.devices[][] | select(.name == "iPhone 17")] | last | .udid')
xcrun simctl bootstatus "$phone" -b >/dev/null
xcodegen generate --quiet
xcodebuild build-for-testing -quiet -project CallTests.xcodeproj -scheme CallTests \
  -destination "id=$phone" -derivedDataPath "$out/build" || exit 1
./probe.sh "$out" || exit 1
# シミュレーターは、動き始めの数分は準備で重く、通信も操作も間に合わないことがある
sleep 300

# 名前、試験、相手の役、音声の部品（engine＝実機と同じ、省くとシミュレーター用）
scenario() {
  local name=$1 test=$2 role=$3 engine=${4:-}
  rm -f "${out:?}/${name:?}-steps.log" "${out:?}/${name:?}-probe.log" "${out:?}/${name:?}.bad" "${out:?}/${name:?}"-stack-* "${out:?}/echo" "${out:?}/other" "${out:?}/hold" "${out:?}/quiet" "${out:?}/talk"
  echo "== $name"
  xcrun simctl terminate "$phone" $id 2>/dev/null
  # カメラの試験は、最初の許可の確認から始める。断った答えを残さないよう、終わった後にも消す
  [ "$test" = testCamera ] && xcrun simctl uninstall "$phone" $id
  xcrun simctl install "$phone" "$app"
  touch "$out/$name.start"
  : >"$out/$name-peer.log"
  local peer=
  [ "$role" != none ] && { python peer.py "$role" "$out" >"$out/$name-peer.log" 2>&1 & peer=$!; }
  # 見る側の試験は、相手の配信が始まってから動かす。準備の直後は、サーバーの返事が遅い
  [ "$role" = broadcast ] && for _ in $(seq 60); do grep -q "入った" "$out/$name-peer.log" && break; sleep 1; done
  python -u host.py "$out/$name-steps.log" "$out" >"$out/$name-host.log" 2>&1 &
  local host=$! moved= os=
  [ "$test" = testHeadset ] && { python -u audio.py "$out" other >>"$out/audio.log" 2>&1 & moved=$!; }
  xcrun simctl spawn "$phone" log stream --level debug --style compact \
    --predicate 'process == "Runner" OR (process == "runningboardd" AND eventMessage CONTAINS "remoteAssist")' >"$out/$name-app.log" 2>&1 &
  local log=$!
  # シミュレーターが無視する「裏のアプリを止める」というOSの判断を、代わりに実行する
  [ -n "${lifecycle:-}" ] && { sudo "$(command -v python)" -u lifecycle.py "$out/$name-app.log" >"$out/$name-os.log" 2>&1 & os=$!; }
  sleep 3
  # TEST_RUNNER_ を付けた値は試験に、続けて APP_ を付けた値はアプリに渡る
  env TEST_RUNNER_SCENARIO="$name" TEST_RUNNER_OUTPUT="$out" \
    TEST_RUNNER_APP_DYLD_INSERT_LIBRARIES="$out/probe.dylib" TEST_RUNNER_APP_PROBE_LOG="$out/$name-probe.log" \
    ${engine:+TEST_RUNNER_APP_ENGINE_AUDIO=1} \
    xcodebuild test-without-building -project CallTests.xcodeproj -scheme CallTests -destination "id=$phone" \
    -derivedDataPath "$out/build" -only-testing "CallTests/CallTests/$test" >"$out/$name-test.log" 2>&1
  echo "結果: $(grep -oE "TEST EXECUTE (SUCCEEDED|FAILED)" "$out/$name-test.log")"
  sleep 4
  kill $peer $host $log $moved 2>/dev/null
  pkill -x yes
  pkill -CONT -f "livekit-server|uvicorn"
  [ -n "$os" ] && sudo pkill -f lifecycle.py
  SwitchAudioSource -t input -s "BlackHole 2ch" >/dev/null
  SwitchAudioSource -t output -s "BlackHole 16ch" >/dev/null
  [ "$test" = testCamera ] && xcrun simctl uninstall "$phone" $id
  # 操作、アプリの中の出来事、相手に届いた量、スピーカーから出た音を、時刻の順に並べる
  {
    sed 's/^\([0-9:]*\) /\1 [操作] /' "$out/$name-steps.log"
    sed 's/^\([0-9:]*\) /\1 [アプリ] /' "$out/$name-probe.log"
    sed 's/^\([0-9:]*\) /\1 [Mac] /' "$out/$name-host.log"
    # アプリが書き出した言葉（取り込みの失敗の理由など）
    grep -aE "flutter: |\[CaptureFrame\]" "$out/$name-app.log" | cut -c1-400 | tail -400 |
      sed -E 's/^[0-9-]+ ([0-9:]{8})[^ ]* .*(flutter: |\[CaptureFrame\])/\1 [アプリ] \2/' | grep -E "^[0-9:]{8} "
    [ -n "$os" ] && grep -E "^[0-9:]{8}" "$out/$name-os.log" | sed 's/^\([0-9:]*\) /\1 [OS] /'
    grep -v libwebrtc "$out/$name-peer.log" | grep -E "^[0-9:]{8}" | sed 's/^\([0-9:]*\) /\1 [相手] /'
    first=$(head -1 "$out/$name-steps.log" | cut -d' ' -f1)
    awk -v first="${first:-99}" '$1 >= first {now = $1; $1 = ""; print now, "[Mac] CPUの空き" $0}' "$out/cpu.log"
    awk -v first="${first:-99}" '$1 >= first' "$out/audio.log" | sed 's/^\([0-9:]*\) /\1 [音] /'
  } | sort -s -k1,1 | tee "$out/$name.txt"
  grep -E "error:|Traceback|Error" "$out/$name-test.log" "$out/$name-peer.log" "$out/$name-host.log" | cut -c1-300 | head -10
  grep -q Traceback "$out/$name-peer.log" && tail -3 "$out/$name-peer.log"
  # アプリの記録には、サーバーを待っていたことが残らない。サーバーに届いたかを見る
  grep -q "TEST EXECUTE SUCCEEDED" "$out/$name-test.log" || { echo "--- サーバーへの問い合わせ"; tail -20 "$out/api.log"; }
  local stack
  for _ in $(seq 60); do pgrep -x spindump >/dev/null || break; sleep 1; done
  for stack in "$out/$name"-stack-*; do
    # アプリと、アプリが返事を待つことのあるOSの処理だけを出す
    [ -e "$stack" ] || continue
    echo "--- アプリの中: $stack"
    sudo grep -E "^(Duration|Active cpus|Total CPU Time):" "$stack"
    sudo awk '/^Process: /{p = $2} /^CPU Time: /{gsub(/[<s]/, "", $3); used[p] += $3} END {for (p in used) print used[p] "秒", p}' "$stack" | sort -rn | head -8
    sudo awk '/^Process: /{on = /^Process: +(Runner|runningboardd|SpringBoard) /} on' "$stack" | cut -c1-200 | head -1500
  done
  # 映像がほとんど動かない不具合は、画面の言葉を見るだけでは分からない
  if [ "$role" != none ] && grep -q "TEST EXECUTE SUCCEEDED" "$out/$name-test.log"; then
    local fast
    if [ "$role" = broadcast ]; then
      fast=$(grep -cE "届いた映像 ([5-9]|[1-9][0-9])" "$out/$name-probe.log")
    else
      fast=$(grep -cE "iPhoneから: 映像 +([5-9]|[1-9][0-9])" "$out/$name-peer.log")
    fi
    echo "滑らかな映像（毎秒5枚以上）が届いた記録: ${fast}行"
    [ "$fast" -ge 5 ] || { echo "映像が、滑らかに届いていない"; touch "$out/$name.bad"; }
  fi
  # 配信中のアプリに戻った後、映像がまた届いたか。画面の言葉は「配信中」のままなので、相手の側で見る
  if [ "$role" = watch ]; then
    awk '
      function check() { if (at && live && n >= 5) { print at "に戻った後、相手に届いた映像: 最大 " most "枚/秒"; if (most == 0) stuck = 1 } }
      /\[操作\] ★/ { check(); at = "" }
      /\[操作\] ★ .*アプリに戻った/ { at = $1; live = 0; n = 0; most = 0 }
      at && /\[操作\] 画面（.*Live now/ { live = 1 }
      at && /iPhoneから: 映像/ { match($0, /映像 +[0-9.]+/); fps = substr($0, RSTART, RLENGTH); gsub(/[^0-9.]/, "", fps); n++; if (fps + 0 > most) most = fps + 0 }
      END { check(); exit stuck }' "$out/$name.txt" || { echo "戻った後の映像が、相手に届いていない"; touch "$out/$name.bad"; }
  fi
  # 答えの読み上げが進んだか。その音はスピーカーの記録に残らないので、再生の部品の時計で見る
  if [[ $test = testVoice || $test = testHands ]]; then
    local played
    played=$(grep -cE "再生: 0\.[1-9][0-9]*秒目 状態 2" "$out/$name-probe.log")
    echo "読み上げが進んだ記録: ${played}回"
    [ "$played" -ge 2 ] || { echo "読み上げが、進んでいない"; touch "$out/$name.bad"; }
  fi
  # 圏外から戻って入り直した後に、iPhoneの声が相手に届いたか。届いていなくても、画面は「翻訳中」になる
  if [ "$test" = testOffline ] && grep -q "TEST EXECUTE SUCCEEDED" "$out/$name-test.log"; then
    local back next heard first picked
    while read -r back next; do
      read -r heard first < <(sed -nE 's/^([0-9:]{8}) iPhoneから: .* 声 ([0-9.]+)秒 訳の声.*/\1 \2/p' "$out/$name-peer.log" |
        awk -v back="$back" -v next_="$next" '$1 > back && $1 <= next_ {sum += $2; if ($2 > 0 && !at) at = $1} END {print sum + 0, at ? at : "なし"}')
      picked=$(awk -v back="$back" -v next_="$next" '/マイクの音: / && $1 > back && $1 <= next_ {if (seen && $6 > last) sum += $6 - last; last = $6; seen = 1} END {print sum + 0}' "$out/$name-probe.log")
      echo "${back}に戻った後、相手に届いたiPhoneの声: ${heard}秒（最初は ${first}）、マイクに入った音の大きさ: ${picked}"
      awk -v heard="$heard" 'BEGIN {exit !(heard >= 0.5)}' && continue
      # マイクに入れた声は1回で0.15ほど、スピーカーから出た訳の声の回り込みは0.003ほど。
      # 0.03より小さければ、録音が止まった後に、マイクではない装置から録り直している
      echo "戻った後の声が、相手に届いていない"
      touch "$out/$name.bad"
    done < <(awk '/返事が来るようになった/ {back = $1} back && (/返事が来なくなった/ || /押した: 終了/) {print back, $1; back = ""}' "$out/$name-steps.log")
  fi
  # アプリが異常終了していたら、止まる直前の知らせと、記録そのものを残す
  if find ~/Library/Logs/DiagnosticReports -name "Runner-*.ips" -newer "$out/$name.start" -exec cp {} "$out/" \; -print | grep .; then
    grep -a " F  Runner\[" "$out/$name-app.log" | tail -3 | cut -c1-300
    find "$out" -name "Runner-*.ips" -newer "$out/$name.start" -exec python crash.py {} \;
  fi
}

# 動き始めのMacが重くて、試し始める前に止まったときだけ、2回までやり直す。
# 試し始めた後の失敗は、やり直して通っても、不具合を隠すことになる
try() {
  local turn
  for turn in 1 2 3; do
    [ "$turn" = 1 ] || echo "::warning::$1 は、試し始める前に止まったので、やり直した（${turn}回目）"
    scenario "$@"
    if grep -q "TEST EXECUTE SUCCEEDED" "$out/$1-test.log"; then
      [ -e "$out/$1.bad" ] && failed=1
      return
    fi
    grep -qE "★ (通話が始まった|試し始めた)" "$out/$1-steps.log" && break
  done
  failed=1
}

failed=0
: >"$out/audio.log"
python -u audio.py "$out" usual >>"$out/audio.log" 2>&1 &
audio=$!
# 重いMacでは、声を入れる道具の準備に15秒以上かかる。動かないまま試すと、アプリの不具合に見えてしまう
for _ in $(seq 60); do grep -q "iPhoneのスピーカー" "$out/audio.log" && break; sleep 5; done
grep -q "iPhoneのスピーカー" "$out/audio.log" || { echo "声を入れる道具が動かない"; cat "$out/audio.log"; exit 1; }
# 5秒ごとの、CPUの空きと、使っている処理の上位3つ。混んでいると、裏のアプリは優先度が低いので動けなくなる
TZ=UTC top -l 0 -s 5 -n 3 -o cpu -stats cpu,command | awk '
  /^20[0-9][0-9]\// {if (now) print now, idle used; fflush(); now = $2; used = ""}
  /^CPU usage/ {idle = $7}
  /^[0-9]+\.[0-9]+ / {cpu = int($1); $1 = ""; used = used " /" $0 " " cpu "%"}' >"$out/cpu.log" &
cpu=$!
trap 'kill $audio $cpu 2>/dev/null; pkill -x top' EXIT

for scene in $scenes; do
  case $scene in
    watch) try watch testWatch broadcast engine ;;         # 見る側で、ホームに戻る、画面を閉じる
    broadcast) try broadcast testBroadcast watch engine ;; # 配信する側で、ホームに戻る、画面を閉じる
    long) try long testLong broadcast engine ;;            # 画面を閉じたまま5分半
    phone) try phone testPhone watch engine ;;             # 通話中に電話がかかってくる
    recall) lifecycle=1 try recall testRecall watch engine ;; # 裏にいる間に、短い電話がくり返しかかってくる
    recalls) lifecycle=1 try recalls testRecalls watch engine ;; # 同じことを30回
    busy) lifecycle=1 try busy testBusy watch engine ;;      # 同じことを、わざとMacを忙しくして
    hold) try hold testHold broadcast engine ;;            # 見る側で、相手と自分が保留になる
    ask) try ask testAsk broadcast engine ;;               # AIに聞く。相手の保留と、終わった後の要約
    alone) try alone testAlone none ;;                     # 通話をせずに、写真を撮ってAIに聞く
    voice) try voice testVoice none engine ;;              # 写真について声で聞き、答えの読み上げを鳴らす
    hands) try hands testHands none engine ;;              # 話すだけでAIに聞く。マイクには、Macが読み上げた言葉を入れる
    offline) try offline testOffline broadcast engine ;;   # 通話中と、1人で聞くときに、サーバーから返事が来なくなる
    headset) try headset testHeadset broadcast engine ;;   # イヤホンの付け外しと、音の回り込み
    taps) try taps testTaps broadcast engine ;;            # 通話中に何度も押して、アプリに届くかを数える
    camera) try camera testCamera watch engine ;;          # カメラの許可、前後の切り替え、向き
    *) echo "知らない場面: $scene" && failed=1 ;;
  esac
done
exit $failed

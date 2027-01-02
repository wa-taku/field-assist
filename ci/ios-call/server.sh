#!/usr/bin/env bash
# サーバー一式（PostgreSQL、LiveKit、API、翻訳エージェント）を、Macの中で直接動かす。翻訳、要約、作業支援AIはテスト用
# 使い方: server.sh 記録を置くフォルダ
set -euo pipefail
cd "$(dirname "$0")/../../server"
out=$1
export PATH="$(brew --prefix postgresql@18)/bin:$PATH"

# 鍵は、この試験の間だけ使う
secret=$(openssl rand -hex 24)
export LIVEKIT_API_KEY=devkey LIVEKIT_API_SECRET=$secret SESSION_SECRET=$secret ACCESS_CODE=dev-code
export LIVEKIT_URL=ws://127.0.0.1:7880 TRANSLATION_ENGINE=fake
export SUMMARY_ENGINE=fake ASSIST_ENGINE=fake ASSIST_VOICE=fake
export DATABASE_URL=postgresql://assist@127.0.0.1:5432/assist
# 翻訳エージェントが、字幕を保存するために使う
export API_URL=http://127.0.0.1:8000

initdb -D "$out/db" -U assist -A trust >"$out/postgres.log"
pg_ctl -D "$out/db" -l "$out/postgres.log" -w start >/dev/null
createdb -h 127.0.0.1 -U assist assist

cat >"$out/livekit.yaml" <<EOF
port: 7880
rtc: {tcp_port: 7881, udp_port: 7882, use_external_ip: false, force_tcp: ${TCP_ONLY:-false}}
keys: {devkey: $secret}
webhook: {api_key: devkey, urls: ["http://127.0.0.1:8000/v1/livekit/webhook"]}
EOF
# iPhoneと同じように、このMacのアドレスでつなぐ
nohup livekit-server --config "$out/livekit.yaml" --node-ip "$(ipconfig getifaddr en0)" >"$out/livekit.log" 2>&1 &
nohup python -m uvicorn --factory api.main:app_from_env --host 127.0.0.1 --port 8000 >"$out/api.log" 2>&1 &
sleep 2
nohup python -m agent.main start >"$out/agent.log" 2>&1 &

for _ in $(seq 60); do
  if grep -q "registered worker" "$out/agent.log" && curl -sf http://127.0.0.1:8000/healthz >/dev/null; then
    echo "サーバーが動いています"
    exit 0
  fi
  sleep 1
done
tail -20 "$out"/{livekit,api,agent}.log
exit 1

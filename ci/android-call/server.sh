#!/usr/bin/env bash
# サーバー一式をDockerで動かす。翻訳、要約、作業支援AIはテスト用
# 使い方: server.sh 記録を置くフォルダ
set -euo pipefail
out=$1
cd "$(dirname "$0")/../../server"

# 鍵は、この試験の間だけ使う
cat >"$out/settings" <<END
COMPOSE_PROFILES=local
HOST_IP=$(hostname -I | cut -d' ' -f1)
LIVEKIT_API_SECRET=$(openssl rand -hex 32)
SESSION_SECRET=$(openssl rand -hex 32)
ACCESS_CODE=dev-code
TRANSLATION_ENGINE=fake
SUMMARY_ENGINE=fake
ASSIST_ENGINE=fake
ASSIST_VOICE=fake
END
compose() { docker compose --file compose.yaml --env-file "$out/settings" "$@"; }
compose up --build --detach
for _ in $(seq 60); do
  if compose logs agent 2>/dev/null | grep "registered worker" >/dev/null && curl -sf http://127.0.0.1:8000/healthz; then
    echo "サーバーが動いています"
    exit 0
  fi
  sleep 1
done
compose logs --tail 40
exit 1

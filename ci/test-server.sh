#!/usr/bin/env bash
# サーバーのテスト。配るものと同じイメージを作り、手元と同じ compose.yaml で一式を動かして、音声を流して確かめる
# 録画は、保存先の代わり（Azurite）に残して再生まで試す。ポート8000、7880〜7882、10000を使うので、動かしている
# サーバーは先に止める
set -euo pipefail
cd "$(dirname "$0")/../server"

settings=$(mktemp)
compose() { docker compose --project-name remote-assist-test --file compose.yaml --env-file "$settings" "$@"; }
finish() {
  status=$?
  [ $status -eq 0 ] || compose logs --tail 40 api agent recorder livekit || true
  compose down --volumes --timeout 5 >/dev/null 2>&1 || true
  rm -f "$settings"
  exit $status
}
trap finish EXIT

code=$(openssl rand -hex 10)
secret=$(openssl rand -hex 32)
host=$(hostname -I | cut -d' ' -f1)
cat >"$settings" <<END
COMPOSE_PROFILES=local,recording
HOST_IP=$host
LIVEKIT_API_SECRET=$secret
ACCESS_CODE=$code
SESSION_SECRET=$(openssl rand -hex 32)
TRANSLATION_ENGINE=fake
SUMMARY_ENGINE=fake
ASSIST_ENGINE=fake
AZURE_STORAGE_ACCOUNT=local
AZURE_STORAGE_KEY=$(openssl rand -base64 32)
AZURE_BLOB_ENDPOINT=http://azurite:10000/local
AZURE_BLOB_PUBLIC_ENDPOINT=http://$host:10000/local
END

compose up --build --detach
compose exec --no-TTY postgres createdb --username assist assist_test
for _ in $(seq 60); do
  if compose logs agent 2>/dev/null | grep "registered worker" >/dev/null; then break; fi
  sleep 1
done

compose run --rm --no-deps --no-TTY --user root \
  --volume "$PWD/tests:/app/tests:ro" \
  --volume "$PWD/samples:/app/samples:ro" \
  --volume "$PWD/pytest.ini:/app/pytest.ini:ro" \
  --volume "$PWD/requirements.txt:/app/requirements.txt:ro" \
  --volume "$PWD/requirements-dev.txt:/app/requirements-dev.txt:ro" \
  --volume "$PWD/../app/lib/core/languages.dart:/app/lib/core/languages.dart:ro" \
  --env PYTHONDONTWRITEBYTECODE=1 \
  --env TEST_DATABASE_URL=postgresql://assist:assist@postgres/assist_test \
  --env E2E_API_URL=http://api:8000 \
  --env "E2E_ACCESS_CODE=$code" \
  --env LIVEKIT_URL=ws://livekit:7880 \
  api sh -c "pip install --quiet --root-user-action ignore -r requirements-dev.txt && python -m pytest -p no:cacheprovider -ra"

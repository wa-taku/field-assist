#!/usr/bin/env bash
# VMの最初の起動で、LiveKitの秘密の値と証明書をKey Vaultから読み、LiveKitを起動する
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source=/dev/null
source ./settings
secret=$(./secret.sh "$SECRET_URL")
umask 077 # ほかの利用者に読ませない
{
  cat settings
  echo "LIVEKIT_API_SECRET=$secret"
} >.env
./renew.sh
docker compose up --detach

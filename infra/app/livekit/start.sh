#!/usr/bin/env bash
# VMの最初の起動で、LiveKitの秘密の値をKey Vaultから読み、LiveKitと録画サーバーを起動する
#   start.sh （Key Vaultの中のURL）
set -euo pipefail
cd "$(dirname "$0")"

# VMに付けたIDで、Key Vaultを読む権限を受け取る。VMの中からだけ使える窓口
metadata=${METADATA_URL:-http://169.254.169.254}
get() { curl --silent --show-error --fail --retry 20 --retry-delay 15 --retry-all-errors "$@"; }

token=$(get --header "Metadata: true" \
  "$metadata/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https%3A%2F%2Fvault.azure.net" |
  jq --exit-status --raw-output .access_token)
secret=$(get --header "Authorization: Bearer $token" "$1?api-version=7.4" | jq --exit-status --raw-output .value)

umask 077 # ほかの利用者に読ませない
{
  cat settings
  echo "LIVEKIT_API_SECRET=$secret"
} >.env
docker compose up --detach

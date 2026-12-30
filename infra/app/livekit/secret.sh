#!/usr/bin/env bash
# VMに付けたIDでKey Vaultにサインインし、秘密の値を1つ出力する
#   secret.sh （Key Vaultの中のURL）
set -euo pipefail

# IDの権限を受け取る。VMの中からだけ使える窓口
metadata=${METADATA_URL:-http://169.254.169.254}
get() { curl --silent --show-error --fail --retry 20 --retry-delay 15 --retry-all-errors "$@"; }

token=$(get --header "Metadata: true" \
  "$metadata/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https%3A%2F%2Fvault.azure.net" |
  jq --exit-status --raw-output .access_token)
value=$(get --header "Authorization: Bearer $token" "$1?api-version=7.4" | jq --raw-output '.value // ""')
if [ -z "$value" ]; then
  echo "値がまだ入っていません: $1（証明書なら、ドメインの確認が終わっていません）" >&2
  exit 1
fi
printf '%s\n' "$value"

#!/usr/bin/env bash
# 証明書をKey Vaultから取り、変わっていれば入れ替える。最初の起動のときと、毎日1回動く
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source=/dev/null
source ./settings
umask 077
pfx=$(mktemp)
trap 'rm -f "$pfx"' EXIT
./secret.sh "$CERTIFICATE_URL" | base64 --decode >"$pfx"
./certificate.sh "$pfx"

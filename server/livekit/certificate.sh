#!/usr/bin/env bash
# App Service証明書（PFX）を、通話に使える形に直して入れ替える
#   certificate.sh （PFXファイル）
#
# スマートフォンアプリの通話の部品は、決まった認証局しか信頼しない。App Service証明書の元（GoDaddyのR1）は
# 入っていないので、入っているG2（godaddy-root.pem）までのつなぎの証明書（godaddy-chain.pem）を必ず付ける。
# G2までつながらない証明書には入れ替えない
set -euo pipefail
umask 077
pfx=$(realpath "$1")
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# 古い形の暗号で作られたPFXは、-legacy を付けないと読めない
read_pfx() {
  openssl pkcs12 -in "$pfx" -passin pass: "$@" 2>/dev/null || openssl pkcs12 -legacy -in "$pfx" -passin pass: "$@"
}
read_pfx -nocerts -nodes | openssl pkey -out "$work/key.pem"
read_pfx -clcerts -nokeys | openssl x509 -out "$work/leaf.pem"

# 発行元の証明書の候補。同じ名前なら先に書いたものが使われるので、つなぎの証明書を先頭に置く
{
  cat godaddy-chain.pem
  read_pfx -cacerts -nokeys
  # GoDaddyが発行元を新しくしたときのために、証明書に書かれた入手先からも取る
  url=$(openssl x509 -in "$work/leaf.pem" -noout -ext authorityInfoAccess 2>/dev/null |
    sed -n 's/.*CA Issuers - URI:\(http.*\)/\1/p' | head -1)
  if [ -n "$url" ] && curl --silent --fail --location --max-time 20 --output "$work/issuer" "$url"; then
    openssl x509 -in "$work/issuer" 2>/dev/null || true
  fi
} >"$work/issuers.pem"

if ! openssl pkcs12 -export -passout pass: -in "$work/leaf.pem" -inkey "$work/key.pem" -out "$work/full.pfx" \
  -chain -untrusted "$work/issuers.pem" -CAfile godaddy-root.pem -no-CApath -no-CAstore; then
  echo "期限が切れているか、アプリが信頼する認証局につながらない証明書なので、入れ替えません（理由は上の行）" >&2
  exit 1
fi
openssl pkcs12 -in "$work/full.pfx" -passin pass: -nodes -out "$work/livekit.pem"

sum=$(sha256sum <"$work/livekit.pem")
if [ "$sum" = "$(cat certs/loaded 2>/dev/null)" ]; then
  echo "証明書は変わっていません"
  exit 0
fi
mkdir -p certs
cp "$work/livekit.pem" certs/livekit.pem.new
mv certs/livekit.pem.new certs/livekit.pem # 書きかけのファイルを読ませない
if [ -n "$(docker compose ps --quiet --status running caddy)" ]; then
  docker compose exec -T caddy caddy reload --force --config /etc/caddy/Caddyfile --adapter caddyfile
fi
echo "$sum" >certs/loaded # 読み込みに失敗したら、次にもう一度行う
echo "証明書を入れ替えました（$(openssl x509 -in "$work/leaf.pem" -noout -enddate)）"

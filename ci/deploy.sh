#!/usr/bin/env bash
# サーバーのプログラムを登録し、infra/app をAzureに反映する
#
# GitHub Actions、Azure Pipelines、手元（az login 済み）のどこからでも同じように動く
#   STATE_STORAGE_ACCOUNT  stateの保存先（必須）
#   PLAN_ONLY=true         何が変わるかを表示するだけで、反映しない
#   ALLOW_DESTROY=true     作り直しや削除を含む変更も反映する
#   IMAGE_TAG              登録する版。指定しなければ、server/ の中身から決める
set -euo pipefail
cd "$(dirname "$0")/.."

: "${STATE_STORAGE_ACCOUNT:?stateの保存先のストレージアカウントを指定してください}"
if [ -z "${IMAGE_TAG:-}" ]; then
  # 中身が同じなら同じ版になるので、サーバーに関係のない変更では作り直さない
  [ -z "$(git status --porcelain server)" ] || { echo "server/ にコミットしていない変更があります" >&2; exit 1; }
  IMAGE_TAG=$(git rev-parse --short=12 HEAD:server)
fi

export TF_IN_AUTOMATION=1 TF_INPUT=0
export TF_VAR_state_storage_account=$STATE_STORAGE_ACCOUNT TF_VAR_image_tag=$IMAGE_TAG
ARM_SUBSCRIPTION_ID=${ARM_SUBSCRIPTION_ID:-$(az account show --query id --output tsv)}
export ARM_SUBSCRIPTION_ID
tf() { terraform -chdir=infra/app "$@"; }

# 公開リポジトリのログは誰でも読めるので、GitHub Actionsでは、サーバーのURLのうちこの環境だけの部分を伏せる
hide_url() {
  local host
  host=$(tf output -raw url 2>/dev/null) || return 0 # まだ一度も反映していない
  if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::add-mask::${host#*.}"; fi
}

plan=$(mktemp)
trap 'rm -f "$plan"' EXIT

# ---- 何が変わるかを調べる ----

tf init -lockfile=readonly -backend-config="storage_account_name=$STATE_STORAGE_ACCOUNT" >/dev/null
hide_url
tf plan -lock-timeout=10m -out="$plan"

destroyed=$(tf show -json "$plan" | jq --raw-output '.resource_changes[]? | select(.change.actions | index("delete")) | .address')
if [ -n "$destroyed" ]; then
  echo "次のものが、削除されるか作り直されます:"
  echo "$destroyed"
fi
[ "${PLAN_ONLY:-false}" != true ] || exit 0
if [ -n "$destroyed" ] && [ "${ALLOW_DESTROY:-false}" != true ]; then
  echo "意図した変更なら、削除を許可して（ALLOW_DESTROY=true）もう一度動かしてください" >&2
  exit 1
fi

# ---- プログラムを登録する ----

group=$(tf show -json "$plan" | jq --raw-output '.planned_values.outputs.resource_group.value')
registry=$(az acr list --resource-group "$group" --query '[0].name' --output tsv)
image=remote-assist-server:$IMAGE_TAG
if az acr repository show --name "$registry" --image "$image" --output none 2>/dev/null; then
  echo "$image は登録済みです"
elif docker info >/dev/null 2>&1; then
  az acr login --name "$registry"
  docker build --platform linux/amd64 --tag "$registry.azurecr.io/$image" server
  docker push --quiet "$registry.azurecr.io/$image"
else # Cloud ShellのようにDockerがないときは、Azureの中で作る
  az acr build --registry "$registry" --image "$image" server
fi

# ---- 反映して、新しい版が動き出すのを待つ ----

tf apply -lock-timeout=10m "$plan"
hide_url
url=$(tf output -raw url)
if [ "$(tf output -raw running)" = true ]; then
  for app in $(tf output -json apps | jq --raw-output '.[]'); do
    ready=false
    for _ in $(seq 60); do
      if az containerapp show --resource-group "$group" --name "$app" --output json |
        jq --exit-status '.properties | .latestRevisionName == .latestReadyRevisionName' >/dev/null; then
        ready=true
        break
      fi
      sleep 10
    done
    if ! $ready; then
      echo "$app の新しい版が動き出しません。前の版があれば、そちらが動き続けています。理由は次で見られます:" >&2
      echo "  az containerapp logs show --resource-group $group --name $app --tail 50" >&2
      exit 1
    fi
    echo "$app: 新しい版が動いています"
  done
  curl --silent --show-error --fail --retry 10 --retry-delay 6 --retry-all-errors --output /dev/null "$url/healthz"
fi
echo "接続先: $url"

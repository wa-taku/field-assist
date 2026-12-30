#!/usr/bin/env bash
# Terraformとスクリプトの検査。Azureには接続しない
set -euo pipefail
cd "$(dirname "$0")/.."

shellcheck ci/*.sh infra/state.sh infra/app/livekit/*.sh server/livekit/*.sh
terraform fmt -check -recursive -diff infra
for stack in setup app; do
  echo "== infra/$stack"
  terraform -chdir="infra/$stack" init -backend=false -input=false -lockfile=readonly >/dev/null
  terraform -chdir="infra/$stack" validate
  terraform -chdir="infra/$stack" test
done

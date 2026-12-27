#!/usr/bin/env bash
# CI/CDの実行環境（Linux）に、決まった版のTerraformを入れる
set -euo pipefail

version=1.17.3
checksum=c020da3e2b9e6ab1484119034bfe4233aa2b1669fc10e2455edded020ccd0510
dir=${RUNNER_TEMP:-$AGENT_TEMPDIRECTORY}/terraform

mkdir -p "$dir"
curl --silent --show-error --fail --retry 3 --output "$dir/terraform.zip" \
  "https://releases.hashicorp.com/terraform/$version/terraform_${version}_linux_amd64.zip"
echo "$checksum  $dir/terraform.zip" | sha256sum --check --quiet
unzip -q "$dir/terraform.zip" terraform -d "$dir"

# 後の手順でも使えるようにする
if [ -n "${GITHUB_PATH:-}" ]; then
  echo "$dir" >>"$GITHUB_PATH"
else
  echo "##vso[task.prependpath]$dir"
fi
"$dir/terraform" version

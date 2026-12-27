#!/usr/bin/env bash
# CI/CDの実行環境に、決まった版のFlutterを入れる
set -euo pipefail

version=3.50.4
dir=${RUNNER_TEMP:-$AGENT_TEMPDIRECTORY}/flutter

git clone --quiet --depth 1 --branch "$version" https://github.com/flutter/flutter.git "$dir"

# 後の手順でも使えるようにする
if [ -n "${GITHUB_PATH:-}" ]; then
  echo "$dir/bin" >>"$GITHUB_PATH"
else
  echo "##vso[task.prependpath]$dir/bin"
fi
"$dir/bin/flutter" --version

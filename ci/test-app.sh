#!/usr/bin/env bash
# アプリの検査とテスト
set -euo pipefail
cd "$(dirname "$0")/../app"

flutter pub get --enforce-lockfile
flutter analyze
flutter test

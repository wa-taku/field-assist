#!/usr/bin/env bash
# アプリに差し込む部品（probe.m）を作る
# 使い方: probe.sh 置くフォルダ
set -euo pipefail
cd "$(dirname "$0")"
xcrun --sdk iphonesimulator clang -dynamiclib -fobjc-arc -Wall -target arm64-apple-ios15.0-simulator \
  -framework Foundation -framework AVFAudio -framework AVFoundation -framework CoreMedia -framework AudioToolbox probe.m -o "$1/probe.dylib"

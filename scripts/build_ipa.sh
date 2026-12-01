#!/usr/bin/env bash
set -euo pipefail
export PATH="/Users/imac/Development/flutter/bin:/Users/imac/Development/tools/git-env/bin:$PATH"
cd "$(dirname "$0")/../app"

flutter pub get

if [[ "${1:-}" == "--unsigned" ]]; then
  echo "Unsigned iOS .ipa yaratilmoqda (AltStore / Sideloadly / TrollStore uchun)..."
  flutter build ios --release --no-codesign
  rm -rf build/ios/ipa Payload
  mkdir -p build/ios/ipa Payload
  cp -r build/ios/iphoneos/Runner.app Payload/Runner.app
  zip -r build/ios/ipa/PairChat-unsigned.ipa Payload
  rm -rf Payload
  echo "TAYYOR: app/build/ios/ipa/PairChat-unsigned.ipa"
else
  echo "Signed iOS .ipa yaratilmoqda (Xcode Developer sertifikati bilan)..."
  flutter build ipa --release --export-options-plist=ios/ExportOptions.plist
  echo "TAYYOR: app/build/ios/ipa/"
fi

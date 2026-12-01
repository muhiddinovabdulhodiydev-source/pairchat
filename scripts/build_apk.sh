#!/usr/bin/env bash
set -euo pipefail
export PATH="/Users/imac/Development/flutter/bin:/Users/imac/Development/tools/git-env/bin:$PATH"
cd "$(dirname "$0")/../app"

flutter pub get
flutter build apk --release
echo "TAYYOR: app/build/app/outputs/flutter-apk/app-release.apk"

#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../backend"
echo "PairChat Backend ishga tushmoqda..."
exec node server.js

#!/usr/bin/env bash
# Unattended `down`: do nothing if nothing is billing.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

if scripts/check-orphans.sh; then
  exit 0
fi
exec scripts/down.sh

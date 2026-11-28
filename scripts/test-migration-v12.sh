#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/migration-v12-checks"

swiftc \
  "$ROOT/Apollo/Database/DatabaseSchema.swift" \
  "$ROOT/tests/Database/MigrationV12Checks.swift" \
  -lsqlite3 \
  -o "$OUT"
"$OUT"

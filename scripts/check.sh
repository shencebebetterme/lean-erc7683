#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
export LEAN_NUM_THREADS="${LEAN_NUM_THREADS:-4}"
lake build
lake env lean -DwarningAsError=true tests/Examples.lean
lake env lean -DwarningAsError=true tests/Audit.lean
lake env leanchecker Intents Main
python3 -B tests/test_cli.py
python3 -B tests/test_certificates.py
lake env leanchecker BatchMain
python3 -B tests/test_batch.py

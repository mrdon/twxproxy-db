#!/bin/bash
# make verify-scripts: see tests/harness/verify_scripts.py
cd "$(dirname "$0")/../.." || exit 1
exec python3 tests/harness/verify_scripts.py "$@"

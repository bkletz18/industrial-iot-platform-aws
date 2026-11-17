#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
rm -rf build
pip install -r requirements.txt --target build --quiet
cp *.py build/
echo "Build ready"
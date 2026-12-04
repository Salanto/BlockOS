#!/usr/bin/env bash
# Build release assets into dist/: tools/build.sh <version>
set -euo pipefail
cd "$(dirname "$0")/.."

version=${1:?usage: tools/build.sh <version>}
rm -rf dist
tools/craftos-run.sh advanced dist /repo/tools/build.lua "$version" /out /repo
echo "Release assets:"
ls -l dist

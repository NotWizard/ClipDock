#!/bin/bash
# Build one isolated benchmark host. Save the executable to compare successive revisions.
set -euo pipefail
cd "$(dirname "$0")/.."
out="build/benchmarks/${1:-current}"
frameworks="$PWD/build/ClipDock.app/Contents/Frameworks"
if [[ ! -d "$frameworks" ]]; then
    echo 'Run Scripts/build.sh first.' >&2
    exit 1
fi
mkdir -p "$out"
cat Scripts/Benchmark.swift Sources/Trove/main.swift > "$out/main.swift"
swiftc -O -whole-module-optimization -target "$(uname -m)-apple-macos14.0" \
    -F "$frameworks" -Xlinker -rpath -Xlinker "$frameworks" \
    Sources/Trove/{App,Core,Support,UI}/*.swift "$out/main.swift" -o "$out/Bench"
echo "$out/Bench --benchmark [model|storage|panel|hidden|images|paste]"

#!/bin/bash
set -euo pipefail

project="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
bundle="${1:-$project/.build/Pyroclast.app}"
output="${2:-$project/.build/benchmarks}"
app="$bundle/Contents/MacOS/Pyroclast"
mkdir -p "$output"

"$app" --benchmark --scenario single-medium --quality high --resolution 2560x1440 \
  --output "$output/medium-high-1440p.json"
"$app" --benchmark --scenario single-medium --quality high --resolution 2560x1440 --scale 1 --temporal off \
  --output "$output/medium-native-rays-1440p.json"
"$app" --benchmark --scenario single-medium --quality high --resolution 2560x1440 --scale 0.6 --temporal off \
  --output "$output/medium-spatial-1440p.json"
"$app" --benchmark --scenario triple --resolution 1920x1080 --output "$output/triple-balanced-1080p.json"
"$app" --benchmark --scenario ten --resolution 1920x1080 --output "$output/ten-balanced-1080p.json"
for scenario in single-small single-large smoke fire inside rapid; do
  "$app" --benchmark --scenario "$scenario" --frames 360 --resolution 1920x1080 --output "$output/$scenario-1080p.json"
done
"$app" --benchmark --scenario sustained --quality high --resolution 2560x1440 --seconds 120 \
  --output "$output/sustained-high-1440p.json"

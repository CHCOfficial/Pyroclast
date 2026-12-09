#!/bin/bash
set -euo pipefail
project="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
bundle="${1:-$project/.build/Pyroclast.app}"
app="$bundle/Contents/MacOS/Pyroclast"
"$app" --cpu-test
"$app" --validate --reference "$project/Validation/reference.json"

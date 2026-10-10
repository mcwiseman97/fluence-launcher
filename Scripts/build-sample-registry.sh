#!/bin/bash
# Rebuilds the sample registry shipped inside the app (App/Resources/Registry) from Examples/extensions.
# Run after changing an example, then commit the result. Package zips are reproducible, so the
# checksums only change when the contents do.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=App/Resources/Registry
rm -rf "$OUT" && mkdir -p "$OUT"
for dir in Examples/extensions/*/; do
  python3 Scripts/fluence-ext pack "$dir" --out "$OUT" >/dev/null
done
python3 Scripts/fluence-ext index "$OUT"/*.zip --name "Fluence Sample Registry" --out "$OUT/index.json"
# Signed with the DEVELOPMENT key; only Debug builds of the app trust it.
swift Scripts/fluence-sign.swift sign "$OUT/index.json" --key Scripts/dev-keys/fluence-DEVELOPMENT-ONLY.private

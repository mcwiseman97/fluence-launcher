#!/bin/bash
# Regression check for the Dock widgets' rate arithmetic: counters that restart (an interface or disk
# disappearing) and values that aren't numbers must never crash the app. Compiles DockFormat.swift alone.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
cp "$ROOT/App/Sources/Dock/DockFormat.swift" "$T/"
cat > "$T/main.swift" <<'SWIFT'
import Foundation
func check(_ ok: Bool, _ name: String) { print(ok ? "ok   " : "FAIL ", name); if !ok { exit(1) } }
check(DockFormat.counterRate(new: 1_000, old: 9_000_000_000, seconds: 1) == 0, "counter that goes backwards is zero activity")
check(DockFormat.counterRate(new: 3_000, old: 1_000, seconds: 2) == 1_000, "normal delta")
check(DockFormat.counterRate(new: 5, old: 1, seconds: 0) == 0, "zero interval")
check(DockFormat.bytes(Double.infinity) == "Zero KB", "infinity formats as zero")
check(DockFormat.bytes(.nan) == "Zero KB", "NaN formats as zero")
check(DockFormat.bytes(1.8e19) != "", "huge value does not trap")
check(DockFormat.bytes(-5) == "Zero KB", "negative formats as zero")
check(DockFormat.percent(.nan) == 0 && DockFormat.percent(7) == 100 && DockFormat.percent(0.456) == 46, "percent clamps")
print("all passed")
SWIFT
swiftc -O "$T/main.swift" "$T/DockFormat.swift" -o "$T/check"
"$T/check"
rm -rf "$T"

#!/bin/bash
# Compiles the counting logic with its fixture checks and runs them.
set -euo pipefail
cd "$(dirname "$0")"

source swift-flags.sh
swiftc "${SWIFT_FLAGS[@]}" Sources/Core.swift Tests/main.swift -o build/checks
build/checks

#!/bin/bash
# Builds and runs the engine self-test (needs Ollama running for the live checks).
set -euo pipefail
cd "$(dirname "$0")"
T=$(mktemp -d)
cp Tests.swift "$T/main.swift"
swiftc -swift-version 5 Engine.swift Features.swift ScreenCopy.swift "$T/main.swift" -o "$T/ghosty-tests"
GHOSTY_HOME="$T/home" "$T/ghosty-tests"

#!/bin/bash
cd "$(dirname "$0")" || exit 1
exec > >(tee test.log) 2>&1
xcrun swiftc -o /tmp/fichero-batch-test Sources/Batch.swift test/main.swift && /tmp/fichero-batch-test "$(pwd)/test"
echo "== fin du test"

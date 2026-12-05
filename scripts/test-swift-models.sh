#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$ROOT/scripts/local-macos-env.sh"
SWIFT_TEST_DIR=$(mktemp -d)
trap 'rm -rf "$SWIFT_TEST_DIR"' EXIT
xcrun swiftc -parse-as-library -swift-version 5 \
    "$ROOT/app/DLiPARebuild/Model/VersionResolver.swift" \
    "$ROOT/app/DLiPARebuild/Model/VersionTitleCache.swift" \
    "$ROOT/app/DLiPARebuild/Model/VersionMetadata.swift" \
    "$ROOT/app/DLiPARebuild/Model/KBSyncCachePolicy.swift" \
    "$ROOT/app/DLiPARebuild/Networking/LicenceRequestPlan.swift" \
    "$ROOT/tests/swift/VersionWorkflowTests.swift" \
    -o "$SWIFT_TEST_DIR/version-workflow-tests"
"$SWIFT_TEST_DIR/version-workflow-tests"

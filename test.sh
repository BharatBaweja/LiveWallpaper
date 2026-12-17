#!/bin/zsh
# Runs the test suite. Needs only the Xcode Command Line Tools.
# The Command Line Tools' Swift Testing macros sometimes fail to load ("plugin for module
# 'TestingMacros' not found"); building again gets past it, so the build is retried.
set -uo pipefail
cd "$(dirname "$0")"
for try in 1 2 3 4 5; do
    if swift build --build-tests > .build/test-build.log 2>&1; then
        exec swift test --skip-build "$@"
    fi
    grep -q "plugin for module 'TestingMacros' not found" .build/test-build.log || { cat .build/test-build.log; exit 1; }
done
echo "The test build kept failing to load Swift Testing's macros; see .build/test-build.log" >&2
exit 1

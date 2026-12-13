#!/bin/sh
# Checks the code without changing it and fails on any finding: SwiftFormat for layout, SwiftLint for
# best practices. ./format.sh fixes most layout findings.
#
#   ./lint.sh            formatting and lint rules, a few seconds
#   ./lint.sh --analyze  also SwiftLint's analyzer, which finds unused code and imports from a full
#                        build. It takes a few minutes.
set -eu

cd "$(dirname "$0")"
for tool in swiftformat swiftlint; do
    if ! command -v "$tool" >/dev/null; then
        printf '%s\n' "$tool is missing. Install it with: brew install swiftformat swiftlint" >&2
        exit 1
    fi
done

swiftformat --lint --quiet .
swiftlint lint --strict --quiet

if [ "${1:-}" = --analyze ]; then
    # The analyzer reads the compiler commands from a build log, and a build only logs the modules it
    # compiles. Touching the sources makes it compile them all, in a build folder of its own.
    find Sources Tests -name '*.swift' -exec touch {} +
    log=.build/analyze.log
    mkdir -p .build
    if ! swift build -v --build-tests --scratch-path .build/analyze >"$log" 2>&1; then
        tail -20 "$log" >&2
        exit 1
    fi
    swiftlint analyze --strict --quiet --compiler-log-path "$log"
fi

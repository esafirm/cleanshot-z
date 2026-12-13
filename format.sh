#!/bin/sh
# Formats the code: SwiftFormat for layout, then SwiftLint's own fixes. Run it before committing.
set -eu

cd "$(dirname "$0")"
for tool in swiftformat swiftlint; do
    if ! command -v "$tool" >/dev/null; then
        printf '%s\n' "$tool is missing. Install it with: brew install swiftformat swiftlint" >&2
        exit 1
    fi
done

swiftformat --quiet .
swiftlint --fix --quiet
# SwiftLint's fixes can leave layout behind, so SwiftFormat has the last word.
swiftformat --quiet .

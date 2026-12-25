#!/bin/zsh
set -euo pipefail

project_root="${0:A:h:h}"
cd "$project_root"
swift test --enable-code-coverage >/dev/null

coverage_path="$(swift test --show-codecov-path)"
profile="${coverage_path:h}/default.profdata"
test -f "$profile"
test_binaries=("${coverage_path:h:h}"/*.xctest/Contents/MacOS/*(N.))
test "${#test_binaries}" -eq 1
test_binary="${test_binaries[1]}"

report="$(xcrun llvm-cov report "$test_binary" -instr-profile="$profile" -ignore-filename-regex='Tests/|Sources/CaffeineModesApp/|Sources/CaffeineModesAppSupport/|\.build/')"
line_coverage="$(print -r -- "$report" | awk '/^TOTAL/ {gsub(/%/, "", $(NF-3)); print $(NF-3)}')"
test -n "$line_coverage"
awk -v coverage="$line_coverage" 'BEGIN { exit !(coverage >= 90.0) }'
printf 'PASS COVERAGE %s%%\n' "$line_coverage"

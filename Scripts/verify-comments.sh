#!/bin/zsh
set -euo pipefail

cd "${0:A:h:h}"
if grep -nE '^[[:space:]]*(try[[:space:]]+)?XCTAssert[[:alnum:]_]*\(.*\)[[:space:]]+//' Tests/**/*.swift; then
    print -u2 "Remove trailing XCTest commentary. Put useful failure context in the assertion message."
    exit 1
else
    result=$?
    (( result == 1 )) || exit "$result"
fi

printf 'PASS Swift assertion comments\n'

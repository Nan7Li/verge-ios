#!/bin/bash
# Shows the latest cloud build: waits at most 50 s, stops at the first failure and prints its errors.
id=$(gh run list -L1 --json databaseId -q '.[0].databaseId')
for _ in 1 2 3 4 5 6; do
  s=$(gh run view "$id" --json status,jobs -q '.status+" "+([.jobs[]|.name+":"+(.conclusion // "")]|join(" "))')
  case "$s" in completed*|*failure*) break;; esac
  sleep 8
done
echo "$id $s"
for j in $(gh run view "$id" --json jobs -q '.jobs[]|select(.conclusion=="failure")|.databaseId'); do
  gh api --allow-escape-sequences "repos/{owner}/{repo}/actions/jobs/$j/logs" | sed 's/\x1b\[[0-9;]*m//g' | cut -c30-330 | grep -E "error|Error|undefined|cannot|unknown|XCTAssert|FAIL|fatal|not ok|\.go:[0-9]" | grep -v "error:0" | awk '!s[$0]++' | head -${1:-40}
done

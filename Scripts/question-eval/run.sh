#!/bin/sh
# Compiles the runner against the app's own question code and runs one system over an items
# file: run.sh rule|haiku|rule-haiku|apple ITEMS.jsonl OUT.jsonl [--custom-words a,b]
# qeval.py run calls this; it is not meant to be run by hand.
set -e
here="$(cd "$(dirname "$0")" && pwd)"
app="$here/../../TypeMeIt/Meetings"
bin="$here/../../build/question-eval/runner"
mkdir -p "$(dirname "$bin")"
swiftc -parse-as-library -O \
	"$here/swift/main.swift" "$here/swift/ClaudeRun.swift" \
	"$app/QuestionSpotter.swift" "$app/QuestionCheck.swift" \
	-o "$bin"
exec "$bin" "$@"

#!/bin/sh
# Runs every spec file, in three programs, each compiled before it runs. CI's "Run all specs" step.
#
# `crystal spec` stays in memory, with all it used to compile, until the specs have ended: about 14 GB for the whole
# suite. Specs that start a compiler of their own (spec/azu/auth/dpop_spec.cr is the first) need 2 GB more, and on a
# 16 GB runner the kernel then kills one of them ("Killed", exit code 137). `crystal build` has ended, and given its
# memory back, before the first spec runs; a third of the files at a time also keeps the compiler itself further from the limit.
#
# Every spec file runs, not a hand-picked list: a file that is not listed is a file that is never run.
set -eu
cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

find spec -name '*_spec.cr' | LC_ALL=C sort > "$work/files"
count=$(wc -l < "$work/files")
parts=3
size=$(((count + parts - 1) / parts))
split -l "$size" -d -a 1 "$work/files" "$work/part"

# The other parts run also when one has failures, so that one run reports them all.
failed=0
for part in $(seq 0 $((parts - 1))); do
  echo "Specs, part $((part + 1)) of $parts: $(wc -l < "$work/part$part") of $count files"
  # shellcheck disable=SC2046 # one argument per file; no spec file has a space in its name
  if crystal build -o "$work/specs" $(cat "$work/part$part"); then
    "$work/specs" || failed=1
  else
    failed=1
  fi
  rm -f "$work/specs"
done
exit "$failed"

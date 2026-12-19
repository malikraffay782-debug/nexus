#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
for test_file in ./*.test.sh; do
  printf 'Running %s\n' "${test_file#./}"
  if ! bash "$test_file"; then
    printf 'FAIL: %s\n' "${test_file#./}" >&2
    exit 1
  fi
done
printf 'PASS: all shell tests\n'

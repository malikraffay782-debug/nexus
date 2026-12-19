#!/usr/bin/env bash
set -euo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/../https_download.sh"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
part=$work/download.part
calls=$work/calls
origin=https://download.invalid/start
landing=https://download.invalid/final
body='mock response body'

curl() {
  if [[ $# != 12 || $1 != -fsS || $2 != --proto || $3 != '=https' ||
    $4 != --proto-redir || $5 != '=https' || $6 != --max-redirs || $7 != 0 ||
    $8 != --output || $9 != "$part" || ${10} != --write-out ||
    ${11} != $'%{http_code}\n%{redirect_url}' ]]; then
    touch "$work/unexpected"
    return 99
  fi
  local -a seen
  mapfile -t seen < "$calls"
  local index=${#seen[@]}
  printf '%s\n' "${12}" >> "$calls"
  if [[ ${12} != "${urls[index]-}" ]]; then
    touch "$work/unexpected"
    return 99
  fi
  printf '%s' "$body" > "$part"
  printf '%s' "${responses[index]}"
  return "${curl_statuses[index]:-0}"
}

fail() {
  printf 'not ok - %s: %s\n' "$name" "$1" >&2
  exit 1
}

run_case() {
  local name=$1 url=$2 expected=$3 diagnostic=$4 part_state=$5
  local status=0 output actual_calls
  : > "$calls"
  printf 'stale' > "$part"
  output=$(https_download_part "$url" "$part" 2>&1) || status=$?
  [[ ! -e "$work/unexpected" ]] || fail 'unexpected curl URL or arguments'
  [[ $status == "$expected" ]] || fail "expected exit $expected, got $status ($output)"
  [[ $output == "$diagnostic"* ]] || fail "unexpected diagnostic: $output"
  actual_calls=$(wc -l < "$calls")
  (( actual_calls == ${#urls[@]} )) || fail "unexpected call count: $actual_calls"
  if [[ $part_state == removed ]]; then
    [[ ! -e "$part" ]] || fail 'part file was not removed'
  else
    [[ -f "$part" && $(< "$part") == "$part_state" ]] || fail 'unexpected part contents'
  fi
  printf 'ok - %s\n' "$name"
}

urls=() responses=() curl_statuses=()
run_case 'rejects HTTP before curl' 'http://download.invalid/start' 1 'Refusing non-HTTPS download URL:' stale
run_case 'rejects file URLs before curl' 'file:///fixture' 1 'Refusing non-HTTPS download URL:' stale
run_case 'rejects an empty URL before curl' '' 1 'Refusing non-HTTPS download URL:' stale

urls=("$origin")
responses=($'302\nhttp://download.invalid/final')
run_case 'rejects an HTTPS-to-HTTP downgrade' "$origin" 1 'Refusing non-HTTPS redirect' removed
responses=($'302\n/relative')
run_case 'rejects a relative target reported by curl' "$origin" 1 'Refusing non-HTTPS redirect' removed
responses=($'302\n')
run_case 'rejects a missing redirect target' "$origin" 1 'Redirect without a target' removed
for control in newline carriage-return tab; do
  case "$control" in
    newline) char=$'\n' ;;
    carriage-return) char=$'\r' ;;
    tab) char=$'\t' ;;
  esac
  responses=($'302\n'"${landing}${char}suffix")
  run_case "rejects a redirect target containing $control" "$origin" 1 'Invalid redirect target' removed
done

responses=(404)
curl_statuses=(22)
run_case 'cleans up when curl fails with an HTTP error' "$origin" 1 'HTTPS download failed:' removed
responses=('') curl_statuses=(28)
run_case 'cleans up when curl times out' "$origin" 1 'HTTPS download failed:' removed
curl_statuses=()
for status in 304 503 000 malformed; do
  responses=("$status")
  run_case "rejects reported status $status" "$origin" 1 "Unexpected HTTP status $status" removed
done
responses=(200)
run_case 'keeps the part on direct HTTPS success' "$origin" 0 '' "$body"

urls=("$origin") responses=()
redirect_codes=(301 302 303 307 308)
for i in "${!redirect_codes[@]}"; do
  target="https://download.invalid/hop/$((i + 1))"
  responses+=("${redirect_codes[i]}"$'\n'"$target")
  urls+=("$target")
done
responses+=(204)
run_case 'allows exactly five HTTPS redirects' "$origin" 0 '' "$body"
responses[5]=$'302\n'"$landing"
run_case 'rejects a sixth HTTPS redirect without fetching its target' "$origin" 1 'Too many HTTPS redirects' removed

printf 'PASS: HTTPS download shell tests\n'

#!/usr/bin/env bash
# Manual HTTPS-only redirect handling shared by repository fetch scripts.
# Source this file; do not execute it as a standalone downloader.
#
# https_download_part URL OUTPUT.part
#   Leaves the final response body in OUTPUT.part on success. The caller must
#   verify that file before atomically moving it into place.

https_download_part() {
  local url="$1"
  local part="$2"
  local current="$url"
  local meta status next
  local hops=0
  local max_redirects=5

  case "$current" in
    https://*) ;;
    *)
      echo "Refusing non-HTTPS download URL: $current" >&2
      return 1
      ;;
  esac
  rm -f -- "$part"

  while true; do
    # No --location: each redirect is inspected here. curl's redirect_url is
    # the absolute URL it would follow; a relative/empty result is rejected
    # rather than guessed. --proto also covers any curl internal redirect.
    if ! meta="$(curl -fsS \
      --proto '=https' \
      --proto-redir '=https' \
      --max-redirs 0 \
      --output "$part" \
      --write-out $'%{http_code}\n%{redirect_url}' \
      "$current")"; then
      rm -f -- "$part"
      echo "HTTPS download failed: $current" >&2
      return 1
    fi

    status="${meta%%$'\n'*}"
    next=""
    if [[ "$meta" == *$'\n'* ]]; then
      next="${meta#*$'\n'}"
    fi
    if [[ "$next" == *$'\n'* || "$next" == *$'\r'* || "$next" == *$'\t'* ]]; then
      rm -f -- "$part"
      echo "Invalid redirect target from $current" >&2
      return 1
    fi

    case "$status" in
      301|302|303|307|308)
        if [[ -z "$next" ]]; then
          rm -f -- "$part"
          echo "Redirect without a target from $current" >&2
          return 1
        fi
        case "$next" in
          https://*) ;;
          *)
            rm -f -- "$part"
            echo "Refusing non-HTTPS redirect from $current to $next" >&2
            return 1
            ;;
        esac
        hops=$((hops + 1))
        if (( hops > max_redirects )); then
          rm -f -- "$part"
          echo "Too many HTTPS redirects for $url (cap $max_redirects)" >&2
          return 1
        fi
        current="$next"
        ;;
      2??)
        # The current URL was validated at the start of this iteration and
        # every redirect target was validated before assignment.
        case "$current" in
          https://*) return 0 ;;
          *)
            rm -f -- "$part"
            echo "Refusing non-HTTPS final URL: $current" >&2
            return 1
            ;;
        esac
        ;;
      *)
        rm -f -- "$part"
        echo "Unexpected HTTP status $status for $current" >&2
        return 1
        ;;
    esac
  done
}

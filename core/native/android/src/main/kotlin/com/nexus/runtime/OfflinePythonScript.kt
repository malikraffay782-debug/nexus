package com.nexus.runtime

/**
 * Last-resort guest installer used only when the Android HTTP installer and
 * apt both fail. The section sign is a placeholder for a literal dollar so
 * this raw Kotlin string cannot accidentally interpolate shell variables.
 */
internal object OfflinePythonScript {
    val script: String = """
        export PATH="§PREFIX/bin:/bin:/usr/bin:§PATH"
        export LD_LIBRARY_PATH="§PREFIX/lib:/lib"
        export SSL_CERT_FILE="§PREFIX/etc/tls/cert.pem"
        export CURL_CA_BUNDLE="§PREFIX/etc/tls/cert.pem"
        set -e
        mkdir -p /tmp/nexus-debs
        cd /tmp/nexus-debs
        # Never let a stale or hand-placed deb reach the final dpkg command.
        rm -f -- ./*.deb ./*.part Packages Packages.gz
        # Keep failed indexes and partial downloads out of the guest workspace.
        trap 'rm -f -- ./*.part Packages Packages.gz' EXIT
        BASE="https://packages-cf.termux.dev/apt/termux-main"
        MAX_REDIRECTS=5

        # Manual redirect handling: no -L and no automatic downgrade. On
        # success the response body remains in the caller's .part file.
        https_download_part() {
          local url="§1" part="§2" current meta status next
          current="§url"
          local hops=0
          case "§current" in
            https://*) ;;
            *) echo "Refusing non-HTTPS URL: §current" >&2; return 1 ;;
          esac
          rm -f -- "§part"
          while true; do
            if ! meta="§(curl -fsS \
              --proto '=https' --proto-redir '=https' --max-redirs 0 \
              --output "§part" --write-out '%{http_code}|%{redirect_url}' \
              "§current")"; then
              rm -f -- "§part"
              echo "HTTPS download failed: §current" >&2
              return 1
            fi
            case "§meta" in
              *"|"*) status="§{meta%%|*}"; next="§{meta#*|}" ;;
              *) status="§meta"; next="" ;;
            esac
            if [ -n "§next" ] && printf '%s' "§next" | grep -q '[[:cntrl:]]'; then
              rm -f -- "§part"
              echo "Invalid redirect target from §current" >&2
              return 1
            fi
            case "§status" in
              301|302|303|307|308)
                case "§next" in
                  https://*) ;;
                  *)
                    rm -f -- "§part"
                    echo "Refusing non-HTTPS redirect from §current to §next" >&2
                    return 1
                    ;;
                esac
                case "§next" in
                  *"|"*) rm -f -- "§part"; echo "Invalid redirect target" >&2; return 1 ;;
                esac
                hops=§((hops + 1))
                if [ "§hops" -gt "§MAX_REDIRECTS" ]; then
                  rm -f -- "§part"
                  echo "Too many HTTPS redirects for §url" >&2
                  return 1
                fi
                current="§next"
                ;;
              2??)
                case "§current" in
                  https://*) return 0 ;;
                  *) rm -f -- "§part"; echo "Non-HTTPS final URL" >&2; return 1 ;;
                esac
                ;;
              *)
                rm -f -- "§part"
                echo "Unexpected HTTP status §status for §current" >&2
                return 1
                ;;
            esac
          done
        }

        sha256_of() {
          if command -v sha256sum >/dev/null 2>&1; then
            sha256sum "§1" | awk '{print §1}'
          elif command -v shasum >/dev/null 2>&1; then
            shasum -a 256 "§1" | awk '{print §1}'
          else
            return 127
          fi
        }

        # Authenticate repository metadata against the pinned signer key
        # before trusting any index bytes. gpgv ships in the SHA-256-pinned
        # bootstrap (single-key ring under share/termux-keyring/).
        if ! https_download_part \
          "§BASE/dists/stable/InRelease" "InRelease.part"; then
          echo "InRelease download failed" >&2
          exit 1
        fi
        if [ ! -s "InRelease.part" ]; then
          rm -f -- "InRelease.part"
          echo "empty InRelease; refusing unsigned metadata" >&2
          exit 1
        fi
        mv -f -- "InRelease.part" InRelease
        if ! command -v gpgv >/dev/null 2>&1; then
          echo "gpgv unavailable; refusing to trust an unverified index" >&2
          exit 1
        fi
        KEYRING="§PREFIX/share/termux-keyring/termux-autobuilds.gpg"
        if [ ! -s "§KEYRING" ]; then
          echo "pinned keyring missing: §KEYRING" >&2
          exit 1
        fi
        hdir="§(mktemp -d)" || exit 1
        set +e
        status="§(GNUPGHOME="§hdir" gpgv --keyring "§KEYRING" \
          --status-fd 1 InRelease 2>"§hdir/gpgv.err")"
        gpgv_rc=§?
        set -e
        cat "§hdir/gpgv.err" >&2 || true
        rm -rf -- "§hdir"
        if [ "§gpgv_rc" -ne 0 ]; then
          echo "InRelease verification failed (gpgv rc=§gpgv_rc)" >&2
          exit 1
        fi
        case "§status" in
          *"VALIDSIG CC72CF8BA7DBFA0182877D045A897D96E57CF20C"*) ;;
          *)
            echo "InRelease not signed by the pinned termux-autobuilds key" >&2
            exit 1
            ;;
        esac
        signed="§(awk 'NF==3 && §1 ~ /^[0-9a-f]{64}$/ && §2 ~ /^[0-9]+§/ && §3=="main/binary-aarch64/Packages.gz" { print §1, §2 }' InRelease)"
        signed_n="§(printf '%s\n' "§signed" | grep -c . || true)"
        if [ "§signed_n" != "1" ]; then
          echo "index path not uniquely listed in verified InRelease" >&2
          exit 1
        fi
        signed_sha="§{signed%% *}"
        signed_size="§{signed##* }"

        # The index is authenticated only after its exact bytes match the
        # signed size and SHA256 from the verified InRelease above.
        INDEX_PART="Packages.gz.part"
        if ! https_download_part \
          "§BASE/dists/stable/main/binary-aarch64/Packages.gz" "§INDEX_PART"; then
          exit 1
        fi
        if ! gzip -t "§INDEX_PART"; then
          rm -f -- "§INDEX_PART"
          echo "Invalid Packages.gz; refusing to use it" >&2
          exit 1
        fi
        mv -f -- "§INDEX_PART" Packages.gz
        got_size="§(wc -c < Packages.gz | awk '{ print §1 }')"
        if [ "§got_size" != "§signed_size" ]; then
          echo "Packages.gz size §got_size != signed §signed_size; index not covered by verified InRelease" >&2
          exit 1
        fi
        if ! got_sha="§(sha256_of Packages.gz)"; then
          echo "no sha256 tool; refusing unverified index" >&2
          exit 1
        fi
        if [ "§got_sha" != "§signed_sha" ]; then
          echo "Packages.gz SHA256 mismatch; index not covered by verified InRelease" >&2
          exit 1
        fi
        gzip -dc Packages.gz > Packages

        NEED="openssl3 openssl zlib python libandroid-posix-semaphore libandroid-support libbz2 libcrypt libexpat libffi liblzma libsqlite ncurses ncurses-ui-libs readline gdbm zstd"
        seen_files=""
        for p in §NEED; do
          # Emit NOT_FOUND for an absent package, BAD for an incomplete or
          # ambiguous target stanza, and OK|filename|digest for a safe one.
          entry="§(awk -v pkg="§p" '
            function trim(s) {
              sub(/^[ \t]+/, "", s); sub(/[ \t]+§/, "", s); return s
            }
            function safe_filename(s) {
              return s != "" && s !~ /^\// && s !~ /\\/ &&
                s !~ /\.\./ && s !~ /^[A-Za-z][A-Za-z0-9+.-]*:/ &&
                s !~ /[^A-Za-z0-9._+\/-]/ && s !~ /[[:space:]]/ &&
                s !~ /[?#|]/ && s !~ /\/§/ && s !~ /\/\// &&
                s !~ /(^|\/)\.(\/|§)/
            }
            BEGIN { found=0; bad=0; fn_seen=0; sha_seen=0; fn=""; sha="" }
            /^[ \t]*§/ { if (found) exit; next }
            §1 == "Package:" {
              if (found) exit
              name=trim(substr(§0, index(§0, ":")+1))
              if (name == pkg) found=1
              next
            }
            !found { next }
            §1 == "Filename:" {
              if (fn_seen++) bad=1
              fn=trim(substr(§0, index(§0, ":")+1))
              if (!safe_filename(fn)) bad=1
              next
            }
            §1 == "SHA256:" {
              if (sha_seen++) bad=1
              sha=trim(substr(§0, index(§0, ":")+1))
              if (length(sha) != 64 || sha ~ /[^0-9A-Fa-f]/) bad=1
              next
            }
            END {
              if (!found) { print "NOT_FOUND"; exit 0 }
              if (bad || !fn_seen || !sha_seen) { print "BAD"; exit 0 }
              print "OK|" fn "|" tolower(sha)
            }
          ' Packages)"
          status="§{entry%%|*}"
          rest="§{entry#*|}"
          case "§status" in
            NOT_FOUND)
              echo "skip §p (not in index)"
              continue
              ;;
            BAD)
              echo "refusing §p: missing, duplicate, malformed, or unsafe index fields" >&2
              exit 1
              ;;
            OK)
              fn="§{rest%%|*}"
              want="§{rest#*|}"
              ;;
            *)
              echo "refusing §p: malformed index entry" >&2
              exit 1
              ;;
          esac
          out="§{fn##*/}"
          case "§out" in
            ""|"."|"..")
              echo "refusing §p: unsafe output filename" >&2
              exit 1
              ;;
          esac
          case " §seen_files " in
            *" §out "*)
              echo "refusing duplicate output filename: §out" >&2
              exit 1
              ;;
          esac
          if [ -z "§seen_files" ]; then
            seen_files="§out"
          else
            seen_files="§seen_files §out"
          fi
          part="§{out}.part"
          echo "Downloading §fn"
          if ! https_download_part "§BASE/§fn" "§part"; then
            echo "download failed: §fn" >&2
            exit 1
          fi
          if ! got="§(sha256_of "§part")"; then
            rm -f -- "§part"
            echo "no sha256 tool available; refusing unverified deb" >&2
            exit 1
          fi
          want_lc="§(printf '%s' "§want" | tr 'A-F' 'a-f')"
          if [ "§got" != "§want_lc" ]; then
            echo "SHA256 mismatch: §fn" >&2
            rm -f -- "§part"
            exit 1
          fi
          # Same-directory rename exposes only the verified bytes.
          mv -f -- "§part" "§out"
        done

        echo "Installing verified debs..."
        dpkg -i /tmp/nexus-debs/*.deb 2>>/tmp/dpkg.err
        dpkg --configure -a 2>>/tmp/dpkg.err
        if command -v python3 >/dev/null 2>&1 || command -v python >/dev/null 2>&1; then
          echo "PYTHON_OK"
          python3 --version 2>/dev/null || python --version
          exit 0
        fi
        echo "python missing after offline install" >&2
        tail -30 /tmp/dpkg.err 2>/dev/null >&2 || true
        exit 1
    """.trimIndent().replace("§", '$'.toString())
}

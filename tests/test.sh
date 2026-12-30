#!/usr/bin/env bash
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/cert_gen.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home"
mkdir -p "$HOME"
FAILS=0

check() {
    local name="$1"
    shift
    if "$@" >/dev/null 2>&1; then
        echo "PASS $name"
    else
        echo "FAIL $name"
        FAILS=$((FAILS + 1))
    fi
}

run() { bash "$SCRIPT" "$@" </dev/null; }

OUT="$WORK/out"
check "non-interactive run" run -d t.lab -n "*.x.lab" -i "10.0.0.1-3,10.0.1.5" -o "$OUT" -f
check "apex hostname verifies" openssl verify -CAfile "$OUT/t.lab.ca_root.pem" -verify_hostname t.lab "$OUT/t.lab.crt"
check "wildcard hostname verifies" openssl verify -CAfile "$OUT/t.lab.ca_root.pem" -verify_hostname a.t.lab "$OUT/t.lab.crt"
check "IP SAN verifies" openssl verify -CAfile "$OUT/t.lab.ca_root.pem" -verify_ip 10.0.0.2 "$OUT/t.lab.crt"
check "tls key is 600" test "$(stat -c %a "$OUT/t.lab.tls.key")" = 600
check "pfx is 600" test "$(stat -c %a "$OUT/t.lab.pfx")" = 600
check "no install by default" test ! -e "$HOME/.certs"

CA_BEFORE=$(sha256sum "$OUT/t.lab.ca_root.pem")
check "reuse CA run" run -d t.lab -o "$OUT" -r
check "reuse keeps CA" test "$(sha256sum "$OUT/t.lab.ca_root.pem")" = "$CA_BEFORE"

check "install flag" run -d t.lab -o "$OUT" -r -I
check "installed key" test -f "$HOME/.certs/t.lab.tls.key"

check "bad option fails" bash -c "! bash '$SCRIPT' -x"
check "reversed range fails" bash -c "! bash '$SCRIPT' -d t.lab -i 10.0.0.9-2 -o '$WORK/o2' </dev/null"
check "octet over 255 fails" bash -c "! bash '$SCRIPT' -d t.lab -i 10.0.0.1-300 -o '$WORK/o3' </dev/null"
check "missing domain fails" bash -c "! bash '$SCRIPT' </dev/null"

exit $((FAILS > 0))

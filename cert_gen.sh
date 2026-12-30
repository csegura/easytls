#!/usr/bin/env bash
set -euo pipefail
umask 077

CA_DAYS=3650
LEAF_DAYS=825

usage() {
    local code="${1:-0}"
    cat <<EOF
Usage: $0 [-d domain] [-n extra_dns] [-i ip_ranges] [-o output_dir] [-D days] [-r] [-f] [-I]
  -d  Domain name (e.g. acrbrain.lab). Covers the domain and *.domain
  -n  Extra DNS entries, comma-separated (e.g. '*.css.lab,*.other.lab')
  -i  IP ranges, comma-separated (e.g. '192.168.11.200-230,10.0.0.1')
  -o  Output directory (default: certs)
  -D  Leaf certificate validity in days (default: $LEAF_DAYS)
  -r  Reuse the existing CA in the output directory, sign a new leaf only
  -f  Remove previous files of this domain in the output directory, no prompt
  -I  Copy key, certificate, chain and PFX to ~/.certs
  -h  Show this help

PFX password: set EASYTLS_PFX_PASS, or answer the prompt (default: the domain).
Prompts only appear when stdin is a terminal; otherwise missing optional
values are skipped.
EOF
    exit "$code"
}

die() {
    echo "Error: $*" >&2
    exit 1
}

is_tty() {
    [[ -t 0 ]]
}

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    echo "${s%"${s##*[![:space:]]}"}"
}

validate_dns() {
    [[ "$1" =~ ^(\*\.)?[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || die "invalid DNS name: '$1'"
}

validate_octet() {
    [[ "$1" =~ ^[0-9]{1,3}$ ]] && ((10#$1 <= 255)) || die "invalid IP octet '$1' in '$2'"
}

expand_ip_range() {
    local entry="$1"

    if [[ "$entry" == *:* ]]; then
        [[ "$entry" =~ ^[0-9A-Fa-f:]+$ ]] || die "invalid IPv6 address: '$entry'"
        echo "$entry"
        return
    fi

    [[ "$entry" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}(-[0-9]{1,3})?$ ]] || die "invalid IP or range: '$entry'"

    local base="${entry%.*}"
    local last="${entry##*.}"
    local octet
    for octet in ${base//./ }; do
        validate_octet "$octet" "$entry"
    done

    if [[ "$last" == *-* ]]; then
        local start="${last%-*}"
        local end="${last#*-}"
        validate_octet "$start" "$entry"
        validate_octet "$end" "$entry"
        ((10#$start <= 10#$end)) || die "range start is greater than end: '$entry'"
        local i
        for ((i = 10#$start; i <= 10#$end; i++)); do
            echo "${base}.${i}"
        done
    else
        validate_octet "$last" "$entry"
        echo "$entry"
    fi
}

generate_ext_file() {
    local domain="$1"
    local extra_dns="$2"
    local ip_ranges="$3"
    local outfile="$4"

    cat > "$outfile" <<'HEADER'
authorityKeyIdentifier  =   keyid:always
basicConstraints        =   critical,CA:FALSE
keyUsage                =   critical,digitalSignature,keyEncipherment
extendedKeyUsage        =   serverAuth,clientAuth
subjectAltName          =   @alt_names
[alt_names]
HEADER

    local dns_idx=2
    echo "DNS.1 = ${domain}" >> "$outfile"
    echo "DNS.2 = *.${domain}" >> "$outfile"

    local entry
    if [[ -n "$extra_dns" ]]; then
        IFS=',' read -ra DNS_ENTRIES <<< "$extra_dns"
        for entry in "${DNS_ENTRIES[@]}"; do
            entry=$(trim "$entry")
            [[ -z "$entry" ]] && continue
            validate_dns "$entry"
            dns_idx=$((dns_idx + 1))
            echo "DNS.${dns_idx} = ${entry}" >> "$outfile"
        done
    fi

    local ip_idx=0 range ip expanded
    if [[ -n "$ip_ranges" ]]; then
        IFS=',' read -ra RANGES <<< "$ip_ranges"
        for range in "${RANGES[@]}"; do
            range=$(trim "$range")
            [[ -z "$range" ]] && continue
            expanded=$(expand_ip_range "$range")
            while IFS= read -r ip; do
                ip_idx=$((ip_idx + 1))
                echo "IP.${ip_idx} = ${ip}" >> "$outfile"
            done <<< "$expanded"
        done
    fi
}

ask() {
    local prompt="$1" default="${2:-}" reply=""
    read -rp "$prompt" reply
    echo "${reply:-$default}"
}

DOMAIN=""
OUT_DIR=""
REUSE_CA=false
FORCE_CLEAN=false
INSTALL=false

while getopts "d:n:i:o:D:rfIh" opt; do
    case $opt in
        d) DOMAIN="$OPTARG" ;;
        n) EXTRA_DNS="$OPTARG" ;;
        i) IP_RANGES="$OPTARG" ;;
        o) OUT_DIR="$OPTARG" ;;
        D) LEAF_DAYS="$OPTARG" ;;
        r) REUSE_CA=true ;;
        f) FORCE_CLEAN=true ;;
        I) INSTALL=true ;;
        h) usage 0 ;;
        *) usage 1 >&2 ;;
    esac
done

command -v openssl >/dev/null || die "openssl is not installed"
[[ "$LEAF_DAYS" =~ ^[0-9]+$ ]] && ((LEAF_DAYS > 0)) || die "-D must be a positive number of days"

if [[ -z "$DOMAIN" ]]; then
    is_tty || die "domain is required (-d)"
    DOMAIN=$(ask "Domain name (e.g. acrbrain.lab): ")
    [[ -z "$DOMAIN" ]] && die "domain is required"
fi
validate_dns "$DOMAIN"
[[ "$DOMAIN" != \** ]] || die "domain must not start with a wildcard"

if [[ -z "${EXTRA_DNS+x}" ]]; then
    EXTRA_DNS=""
    is_tty && EXTRA_DNS=$(ask "Extra DNS entries, comma-separated (leave empty to skip): ")
fi

if [[ -z "${IP_RANGES+x}" ]]; then
    IP_RANGES=""
    is_tty && IP_RANGES=$(ask "IP ranges, comma-separated (e.g. 192.168.11.200-230, empty to skip): ")
fi

if [[ -z "$OUT_DIR" ]]; then
    OUT_DIR="certs"
    is_tty && OUT_DIR=$(ask "Output directory [certs]: " "certs")
fi

CA_KEY="$OUT_DIR/$DOMAIN.ca_root.key"
CA_CRT="$OUT_DIR/$DOMAIN.ca_root.pem"
TLS_KEY="$OUT_DIR/$DOMAIN.tls.key"
TLS_CSR="$OUT_DIR/$DOMAIN.tls.pem"
TLS_CRT="$OUT_DIR/$DOMAIN.crt"
CHAIN="$OUT_DIR/$DOMAIN.chain.pem"
PFX="$OUT_DIR/$DOMAIN.pfx"

mkdir -p "$OUT_DIR"

if $REUSE_CA; then
    [[ -f "$CA_KEY" && -f "$CA_CRT" ]] || die "-r needs $CA_KEY and $CA_CRT"
elif ! $FORCE_CLEAN && is_tty; then
    [[ "$(ask "Remove previous certificates of $DOMAIN in $OUT_DIR? (yes/no) ")" == "yes" ]] && FORCE_CLEAN=true
fi

if $FORCE_CLEAN; then
    for f in "$OUT_DIR/$DOMAIN".*; do
        [[ -f "$f" ]] && rm -f -- "$f"
    done
    rm -f -- "$OUT_DIR/$DOMAIN.ca_root.srl"
fi

if [[ -z "${EASYTLS_PFX_PASS:-}" ]]; then
    EASYTLS_PFX_PASS="$DOMAIN"
    is_tty && EASYTLS_PFX_PASS=$(ask "PFX password [$DOMAIN]: " "$DOMAIN")
fi
export EASYTLS_PFX_PASS

EXT_FILE=$(mktemp)
trap 'rm -f "$EXT_FILE"' EXIT

generate_ext_file "$DOMAIN" "$EXTRA_DNS" "$IP_RANGES" "$EXT_FILE"

echo "> Generated extensions:"
cat "$EXT_FILE"
echo ""

if $REUSE_CA; then
    echo "> Reusing CA $CA_CRT"
else
    echo "> Generate CA private key for $DOMAIN"
    openssl genrsa -out "$CA_KEY" 4096

    echo "> Generate root certificate"
    openssl req -x509 \
                -new \
                -nodes \
                -subj "/C=NA/ST=NA/L=NA/O=$DOMAIN/CN=CA $DOMAIN" \
                -key "$CA_KEY" \
                -sha256 \
                -days "$CA_DAYS" \
                -addext "basicConstraints=critical,CA:TRUE" \
                -addext "keyUsage=critical,keyCertSign,cRLSign" \
                -addext "subjectKeyIdentifier=hash" \
                -out "$CA_CRT"
fi

echo "> Generate TLS private key"
openssl genrsa -out "$TLS_KEY" 2048

echo "> Generate CSR"
openssl req -new \
            -subj "/C=NA/ST=NA/L=NA/O=$DOMAIN/CN=$DOMAIN" \
            -key "$TLS_KEY" \
            -out "$TLS_CSR"

echo "> Sign certificate ($LEAF_DAYS days)"
openssl x509 \
    -req \
    -in "$TLS_CSR" \
    -CA "$CA_CRT" \
    -CAkey "$CA_KEY" \
    -CAcreateserial \
    -out "$TLS_CRT" \
    -days "$LEAF_DAYS" \
    -sha256 \
    -extfile "$EXT_FILE"

echo "> Verify certificate"
openssl x509 -noout -subject -dates -ext subjectAltName -in "$TLS_CRT"
openssl verify -CAfile "$CA_CRT" -verify_hostname "$DOMAIN" "$TLS_CRT"

echo "> Generate chain"
cat "$TLS_CRT" "$CA_CRT" > "$CHAIN"
openssl verify -CAfile "$CA_CRT" "$CHAIN"

echo "> Export keychain $DOMAIN.pfx"
openssl pkcs12 \
        -export \
        -inkey "$TLS_KEY" \
        -in "$TLS_CRT" \
        -certfile "$CA_CRT" \
        -out "$PFX" \
        -passout env:EASYTLS_PFX_PASS

if $INSTALL; then
    echo "> Copy files to ~/.certs"
    mkdir -p ~/.certs
    chmod 700 ~/.certs
    cp -f "$PFX" "$TLS_CRT" "$CHAIN" "$TLS_KEY" ~/.certs/
fi

echo "> Done. Certificates generated in $OUT_DIR/"
echo "  Trust $CA_CRT on client devices. Keep $CA_KEY private."

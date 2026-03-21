#!/bin/bash
set -euo pipefail

usage() {
    echo "Usage: $0 [-d domain] [-n extra_dns] [-i ip_ranges] [-o output_dir]"
    echo "  -d  Domain name (e.g. acrbrain.lab)"
    echo "  -n  Extra DNS entries, comma-separated (e.g. '*.css.lab,*.other.lab')"
    echo "  -i  IP ranges, comma-separated (e.g. '192.168.11.200-230,10.0.0.1')"
    echo "  -o  Output directory (default: certs)"
    echo "  -h  Show this help"
    exit 0
}

expand_ip_range() {
    local entry="$1"
    local base="${entry%.*}"
    local last_octet="${entry##*.}"

    if [[ "$last_octet" == *-* ]]; then
        local start="${last_octet%-*}"
        local end="${last_octet#*-}"
        for ((i = start; i <= end; i++)); do
            echo "${base}.${i}"
        done
    else
        echo "$entry"
    fi
}

generate_ext_file() {
    local domain="$1"
    local extra_dns="$2"
    local ip_ranges="$3"
    local outfile="$4"

    cat > "$outfile" <<'HEADER'
authorityKeyIdentifier  =   keyid:always,issuer:always
basicConstraints        =   CA:FALSE
keyUsage                =   digitalSignature, nonRepudiation, keyEncipherment, dataEncipherment
extendedKeyUsage        =   serverAuth,clientAuth
subjectAltName          =   @alt_names
[alt_names]
HEADER

    local dns_idx=1
    echo "DNS.${dns_idx} = *.${domain}" >> "$outfile"

    if [[ -n "$extra_dns" ]]; then
        IFS=',' read -ra DNS_ENTRIES <<< "$extra_dns"
        for entry in "${DNS_ENTRIES[@]}"; do
            dns_idx=$((dns_idx + 1))
            echo "DNS.${dns_idx} = ${entry}" >> "$outfile"
        done
    fi

    if [[ -n "$ip_ranges" ]]; then
        local ip_idx=0
        IFS=',' read -ra RANGES <<< "$ip_ranges"
        for range in "${RANGES[@]}"; do
            while IFS= read -r ip; do
                ip_idx=$((ip_idx + 1))
                echo "IP.${ip_idx} = ${ip}" >> "$outfile"
            done < <(expand_ip_range "$range")
        done
    fi
}

DOMAIN=""
EXTRA_DNS=""
IP_RANGES=""
OUT_DIR=""

while getopts "d:n:i:o:h" opt; do
    case $opt in
        d) DOMAIN="$OPTARG" ;;
        n) EXTRA_DNS="$OPTARG" ;;
        i) IP_RANGES="$OPTARG" ;;
        o) OUT_DIR="$OPTARG" ;;
        h) usage ;;
        *) usage ;;
    esac
done

if [[ -z "$DOMAIN" ]]; then
    read -rp "Domain name (e.g. acrbrain.lab): " DOMAIN
    [[ -z "$DOMAIN" ]] && echo "Domain is required." && exit 1
fi

if [[ -z "$EXTRA_DNS" ]]; then
    read -rp "Extra DNS entries, comma-separated (leave empty to skip): " EXTRA_DNS
fi

if [[ -z "$IP_RANGES" ]]; then
    read -rp "IP ranges, comma-separated (e.g. 192.168.11.200-230): " IP_RANGES
fi

if [[ -z "$OUT_DIR" ]]; then
    read -rp "Output directory [certs]: " OUT_DIR
    OUT_DIR=${OUT_DIR:-certs}
fi

mkdir -p "$OUT_DIR"

read -rp "Remove previous certificates in $OUT_DIR? (yes/no) " yn
case $yn in
    yes )   rm -f "$OUT_DIR"/*.key "$OUT_DIR"/*.pem "$OUT_DIR"/*.srl "$OUT_DIR"/*.crt "$OUT_DIR"/*.pfx "$OUT_DIR"/*.csr ;;
esac

EXT_FILE=$(mktemp /tmp/cert_ext.XXXXXX)
trap 'rm -f "$EXT_FILE"' EXIT

generate_ext_file "$DOMAIN" "$EXTRA_DNS" "$IP_RANGES" "$EXT_FILE"

echo "> Generated extensions:"
cat "$EXT_FILE"
echo ""

echo "> Generate CA private key for $DOMAIN"
openssl genrsa -out "$OUT_DIR/$DOMAIN.ca_root.key" 4096

echo "> Generate root certificate"
openssl req -x509 \
            -new \
            -nodes \
            -subj "/C=NA/ST=NA/L=NA/O=$DOMAIN/CN=CA $DOMAIN" \
            -key "$OUT_DIR/$DOMAIN.ca_root.key" \
            -sha256 \
            -days 3650 \
            -out "$OUT_DIR/$DOMAIN.ca_root.pem"

echo "> Check key"
openssl x509 -in "$OUT_DIR/$DOMAIN.ca_root.pem" -text -noout

echo "> Generate intermediate private key for signing"
openssl genrsa -out "$OUT_DIR/$DOMAIN.tls.key" 2048

echo "> Generate CSR"
openssl req -new \
            -subj "/C=NA/ST=NA/L=NA/O=$DOMAIN/CN=$DOMAIN" \
            -key "$OUT_DIR/$DOMAIN.tls.key" \
            -out "$OUT_DIR/$DOMAIN.tls.pem"

echo "> Sign certificate"
openssl x509 \
    -req \
    -in "$OUT_DIR/$DOMAIN.tls.pem" \
    -CA "$OUT_DIR/$DOMAIN.ca_root.pem" \
    -CAkey "$OUT_DIR/$DOMAIN.ca_root.key" \
    -CAcreateserial \
    -out "$OUT_DIR/$DOMAIN.crt" \
    -days 3560 \
    -sha256 \
    -extfile "$EXT_FILE"

echo "> Verify certificate"
openssl x509 -noout -text -in "$OUT_DIR/$DOMAIN.crt"
openssl verify -CAfile "$OUT_DIR/$DOMAIN.ca_root.pem" "$OUT_DIR/$DOMAIN.crt"

echo "> Generate chain"
cat "$OUT_DIR/$DOMAIN.crt" "$OUT_DIR/$DOMAIN.ca_root.pem" > "$OUT_DIR/$DOMAIN.chain.pem"
openssl verify -CAfile "$OUT_DIR/$DOMAIN.ca_root.pem" "$OUT_DIR/$DOMAIN.chain.pem"

read -rp "PFX password [$DOMAIN]: " PFX_PASS
PFX_PASS=${PFX_PASS:-$DOMAIN}

echo "> Export keychain $DOMAIN.pfx"
openssl pkcs12 \
        -export \
        -inkey "$OUT_DIR/$DOMAIN.tls.key" \
        -in "$OUT_DIR/$DOMAIN.crt" \
        -certfile "$OUT_DIR/$DOMAIN.ca_root.pem" \
        -out "$OUT_DIR/$DOMAIN.pfx" \
        -passin pass:"$PFX_PASS" \
        -passout pass:"$PFX_PASS"

echo "> Set permissions and copy files"
chmod 644 "$OUT_DIR/$DOMAIN.pfx"
chmod 644 "$OUT_DIR/$DOMAIN.tls.key"
mkdir -p ~/.certs
cp "$OUT_DIR/$DOMAIN.pfx" ~/.certs/
cp "$OUT_DIR/$DOMAIN.pfx" ~/
cp "$OUT_DIR/$DOMAIN.crt" ~/.certs/
cp "$OUT_DIR/$DOMAIN.chain.pem" ~/.certs/
cp "$OUT_DIR/$DOMAIN.tls.key" ~/.certs/

echo "> Done. Certificates generated in $OUT_DIR/"

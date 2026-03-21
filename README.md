# EasyTLS — One-Command TLS for Your Home Lab

**Stop wrestling with `openssl` flags. Generate a full CA + TLS chain in seconds.**

Tired of copy-pasting cryptic OpenSSL incantations every time you spin up a new service? Sick of browser warnings when you hit `https://192.168.1.42`? 

This script builds a complete PKI chain — root CA, signed TLS cert with wildcard DNS and IP SANs, chain PEM, and PFX bundle — in a single interactive (or fully scripted) run.

This is the ultimate shortcut for securing your home lab services with trusted TLS certificates, without the headache of manual OpenSSL commands or juggling multiple files.

### Quick start

```bash
# interactive — just answer the prompts
bash cert_gen.sh

# or fully scripted
bash cert_gen.sh -d mylab.local -i "192.168.1.100-120" -o certs
```

Trust the generated CA once, and every certificate it signs is green-locked across all your devices.

---

## Why

| Pain | How EasyTLS fixes it |
|------|-----------------------|
| Multi-step `openssl` commands you never remember | Single script, zero OpenSSL knowledge needed |
| Hardcoded SANs that break when you add a host | Wildcard DNS + IP range expansion built in |
| Browser / curl warnings on local IPs | IP SANs generated automatically from ranges like `192.168.1.200-230` |
| Juggling PEM, PFX, and chain files by hand | All formats exported in one pass |

---

## Overview

The script creates a full PKI chain: a root Certificate Authority (CA), a TLS server certificate signed by that CA, and exports everything into formats ready for server deployment and client trust.

```
CA Root Key (4096-bit RSA)
  |
  v
CA Root Certificate (self-signed, 10-year validity)
  |
  v
TLS Key (2048-bit RSA) --> CSR --> Signed TLS Certificate (dynamic extensions)
                                      |
                                      v
                              Chain PEM + PFX bundle
```

## Files

| File | Purpose |
|------|---------|
| `cert_gen.sh` | Main script — collects parameters, generates extensions, and orchestrates certificate creation |

## Usage

### Interactive mode

```bash
bash cert_gen.sh
```

The script prompts for:
- **Domain** — required (e.g. `romheat.lab`). A wildcard DNS SAN (`*.domain`) is always included automatically.
- **Extra DNS entries** — optional, comma-separated. Additional domain names or wildcards the certificate should be valid for, beyond the primary domain. Useful when a single certificate needs to cover multiple internal domains (e.g. `*.css.lab,*.other.lab`). Each entry becomes a `DNS.N` SAN in the certificate.
- **IP ranges** — optional, comma-separated. IP addresses or ranges that the certificate should be valid for. This allows clients to connect via IP without TLS warnings. Supports single IPs (`10.0.0.1`) and last-octet ranges (`192.168.11.200-230`, which expands to `192.168.11.200`, `192.168.11.201`, ..., `192.168.11.230`). Each IP becomes an `IP.N` SAN in the certificate.
- **Output directory** — defaults to `certs`

### CLI arguments

```bash
bash cert_gen.sh -d romheat.lab -n "*.css.lab" -i "192.168.11.200-230,192.168.1.200-230,172.19.55.200-230" -o certs
```

| Flag | Description |
|------|-------------|
| `-d` | Domain name (required) |
| `-n` | Extra DNS entries, comma-separated |
| `-i` | IP ranges, comma-separated (supports `x.x.x.start-end` and single IPs) |
| `-o` | Output directory (default: `certs`) |
| `-h` | Show help |

## How it works

### Step 1 — Cleanup (optional)

Prompts whether to remove previously generated certificate files.

### Step 2 — Extensions generation

Builds the X.509 v3 extensions dynamically from the provided domain, DNS entries, and IP ranges. IP ranges like `192.168.11.200-230` are expanded into individual `IP.N` entries.

### Step 3 — CA Root Key + Certificate

Generates a **4096-bit RSA** private key and a self-signed root CA certificate valid for **10 years**.

### Step 4 — TLS Key + CSR

Generates a **2048-bit RSA** key for the server and creates a Certificate Signing Request.

### Step 5 — Sign the TLS certificate

The CA signs the CSR using the generated extensions. The certificate is valid for **3560 days**.

### Step 6 — Verification

Dumps certificate details and verifies the chain of trust.

### Step 7 — Chain + PFX export

- Concatenates the TLS cert and CA root into a **chain PEM**.
- Exports a **PKCS#12 (.pfx)** bundle. Prompts for a password (defaults to the domain name).

### Step 8 — Deploy

Copies key files to `~/.certs/` and `~/`.

## Extensions applied

| Extension | Value |
|-----------|-------|
| `authorityKeyIdentifier` | `keyid:always,issuer:always` |
| `basicConstraints` | `CA:FALSE` |
| `keyUsage` | `digitalSignature`, `nonRepudiation`, `keyEncipherment`, `dataEncipherment` |
| `extendedKeyUsage` | `serverAuth`, `clientAuth` |
| `subjectAltName` | DNS wildcards + IP addresses (from parameters) |

## Generated files

All files are created inside the output directory (default: `certs/`).

| File | Description |
|------|-------------|
| `<domain>.ca_root.key` | CA private key (keep secure) |
| `<domain>.ca_root.pem` | CA root certificate (install in client trust stores) |
| `<domain>.tls.key` | TLS server private key |
| `<domain>.tls.pem` | CSR (intermediate artifact) |
| `<domain>.crt` | Signed TLS certificate |
| `<domain>.chain.pem` | Full chain: TLS cert + CA root |
| `<domain>.pfx` | PKCS#12 bundle (key + cert + CA root) |

## Trusting the CA

Install `<domain>.ca_root.pem` as a trusted root CA:

- **Linux:** Copy to `/usr/local/share/ca-certificates/` and run `update-ca-certificates`
- **Windows:** Import into `Trusted Root Certification Authorities` via `certmgr.msc`
- **macOS:** Add to Keychain Access under `System` keychain and set to "Always Trust"

## Verification

```bash
# inspect the TLS certificate
openssl x509 -text -noout -in certs/<domain>.crt

# verify chain of trust
openssl verify -CAfile certs/<domain>.ca_root.pem certs/<domain>.crt

# check SANs
openssl x509 -noout -ext subjectAltName -in certs/<domain>.crt
```
## License

MIT License

Carlos Segura - 2022 
#!/usr/bin/env bash
# Creates a 10-year local self-signed Code Signing certificate in the user's
# login Keychain so macOS TCC preserves Camera & Bluetooth grants across rebuilds.
set -euo pipefail

CERT_NAME="${CERT_NAME:-PresenceLock Local Signer}"
KEYCHAIN="${KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"

if security find-identity -p codesigning "$KEYCHAIN" | grep -Fq "\"$CERT_NAME\""; then
  echo "Certificate \"$CERT_NAME\" already exists in $KEYCHAIN."
  security find-identity -p codesigning "$KEYCHAIN" | grep -F "\"$CERT_NAME\""
  exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/codesign.cnf" <<EOF
[ req ]
default_bits       = 2048
distinguished_name = req_dn
x509_extensions    = v3_codesign
prompt             = no

[ req_dn ]
CN = $CERT_NAME

[ v3_codesign ]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$TMP_DIR/key.pem" \
  -out "$TMP_DIR/cert.pem" \
  -days 3650 \
  -config "$TMP_DIR/codesign.cnf" >/dev/null 2>&1

PASS="tmp-$(openssl rand -hex 12)"
openssl pkcs12 -export -legacy \
  -inkey "$TMP_DIR/key.pem" \
  -in "$TMP_DIR/cert.pem" \
  -out "$TMP_DIR/signer.p12" \
  -passout "pass:$PASS" >/dev/null 2>&1 || \
openssl pkcs12 -export \
  -inkey "$TMP_DIR/key.pem" \
  -in "$TMP_DIR/cert.pem" \
  -out "$TMP_DIR/signer.p12" \
  -passout "pass:$PASS" >/dev/null 2>&1

security import "$TMP_DIR/signer.p12" \
  -k "$KEYCHAIN" \
  -P "$PASS" \
  -T /usr/bin/codesign \
  -T /usr/bin/security >/dev/null

echo "Created and imported \"$CERT_NAME\" into $KEYCHAIN:"
security find-identity -p codesigning "$KEYCHAIN" | grep -F "\"$CERT_NAME\""

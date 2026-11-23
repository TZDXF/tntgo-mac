#!/bin/zsh
set -euo pipefail

IDENTITY='TNT go Local Development'
if security find-identity login.keychain-db 2>/dev/null | grep -q "$IDENTITY"; then
    printf 'Already available: %s\n' "$IDENTITY"
    exit 0
fi

DIR="$HOME/Library/Application Support/TNTGo/Signing"
mkdir -p "$DIR"
chmod 700 "$DIR"
CONFIG="$DIR/codesign.cnf"
KEY="$DIR/private-key.pem"
CERT="$DIR/certificate.pem"
P12="$DIR/identity.p12"

cat > "$CONFIG" <<'EOF'
[req]
prompt = no
distinguished_name = dn
x509_extensions = extensions

[dn]
CN = TNT go Local Development
O = TNT go Local

[extensions]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
EOF

if [[ ! -f "$KEY" || ! -f "$CERT" ]]; then
    openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes -utf8 \
        -keyout "$KEY" -out "$CERT" -config "$CONFIG" >/dev/null 2>&1
fi
PASSWORD="$(openssl rand -hex 32)"
openssl pkcs12 -export -out "$P12" -inkey "$KEY" -in "$CERT" \
    -passout "pass:$PASSWORD" >/dev/null 2>&1
security import "$P12" -k login.keychain-db -P "$PASSWORD" \
    -T /usr/bin/codesign -T /usr/bin/security >/dev/null
rm "$P12"
chmod 600 "$KEY" "$CERT" "$CONFIG"
security find-identity login.keychain-db | grep "$IDENTITY" | sed -E 's/[A-F0-9]{40}/<hash>/g'

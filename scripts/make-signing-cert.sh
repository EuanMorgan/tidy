#!/bin/zsh
# Makes a self-signed code signing certificate in the login keychain, once. scripts/build-app.sh signs with it
# when it is there. macOS ties Full Disk Access to the app's signature, and an ad-hoc signature is different for
# every build, so without this each install loses the access.
set -euo pipefail
name="Tidy Local Signing"
keychain=~/Library/Keychains/login.keychain-db

if security find-certificate -c "$name" "$keychain" >/dev/null 2>&1; then
    echo "$name is already in the login keychain"
    exit 0
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
umask 077
cat > "$work/cert.conf" <<CONF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CONF
# The system openssl writes a .p12 the keychain can read. OpenSSL 3 from Homebrew doesn't without -legacy.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$work/cert.conf" -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -name "$name" -out "$work/cert.p12" -passout pass:tidy
security import "$work/cert.p12" -k "$keychain" -P tidy -T /usr/bin/codesign >/dev/null
echo "Added $name to the login keychain. The first build asks for your password. Choose Always Allow."

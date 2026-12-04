#!/usr/bin/env bash
# signing-identity.sh: creates the stable local code-signing identity once.
#
# Why: an ad-hoc signature is a new identity whenever the binary changes, so
# macOS ties Accessibility and Screen Recording grants to one build only. A
# self-signed identity has a stable designated requirement across rebuilds,
# which is what lets those grants survive `git pull && make install`. The
# identity is local development infrastructure only: it is not a Developer ID
# and does not make a build pass Gatekeeper on another Mac.
#
# The OpenSSL/openssl PKCS#12 details are deliberately boring: macOS's
# LibreSSL writes a PKCS#12 that `security import` accepts, while OpenSSL 3's
# modern default can be rejected. The certificate is marked for code signing,
# imported for `/usr/bin/codesign`, and trusted for code signing in the user's
# trust domain; without that trust setting `security find-identity -v` does
# not report it as valid.
set -euo pipefail

readonly identity="multi-scale local development"
readonly keychain="$HOME/Library/Keychains/login.keychain-db"

fail() {
  {
    echo "make signing-identity: $1"
    echo "  fix: $2"
  } >&2
  exit 1
}

valid_identity() {
  security find-identity -v -p codesigning "$keychain" 2>/dev/null | grep -F "\"$identity\"" >/dev/null
}

if valid_identity; then
  echo "==> Stable signing identity already present: $identity"
  exit 0
fi

if [[ ! -f "$keychain" ]]; then
  fail "the login keychain was not found at ~/Library/Keychains/login.keychain-db" "log in to this Mac's user account once, then rerun \`make signing-identity\`"
fi
if ! command -v /usr/bin/openssl >/dev/null 2>&1; then
  fail "/usr/bin/openssl was not found" "use macOS 14 or later, which includes the LibreSSL openssl command, then rerun \`make signing-identity\`"
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# An untrusted leftover certificate can be repaired in place: export the
# certificate, add the code-signing trust setting, and check the identity as
# it will be checked before every bundle.
if security find-certificate -c "$identity" -p "$keychain" >"$work/existing.pem" 2>/dev/null; then
  security add-trusted-cert -r trustRoot -p codeSign -k "$keychain" "$work/existing.pem" >/dev/null 2>&1 || true
  if valid_identity; then
    echo "==> Trusted the existing stable signing identity: $identity"
    exit 0
  fi
  fail "a certificate named \"$identity\" exists but is not a usable code-signing identity" "remove that certificate in Keychain Access, then rerun \`make signing-identity\`"
fi

cat >"$work/openssl.cnf" <<'OPENSSL'
[ req ]
distinguished_name = dn
x509_extensions = v3_req
prompt = no
[ dn ]
CN = multi-scale local development
O = Laststance.io
[ v3_req ]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
OPENSSL

/usr/bin/openssl req -x509 -newkey rsa:2048 -sha256 -nodes \
  -keyout "$work/key.pem" -out "$work/cert.pem" -days 3650 \
  -config "$work/openssl.cnf" >/dev/null 2>&1 ||
  fail "openssl could not create the self-signed certificate" "run \`/usr/bin/openssl version\` and repair the openssl installation, then rerun \`make signing-identity\`"

# A one-time password protects the PKCS#12 only while it exists in this
# temporary folder. The folder and the password are both discarded after the
# key is in the login keychain.
p12_password="$(/usr/bin/openssl rand -hex 24)"
/usr/bin/openssl pkcs12 -export \
  -inkey "$work/key.pem" -in "$work/cert.pem" \
  -out "$work/identity.p12" -passout "pass:$p12_password" >/dev/null 2>&1 ||
  fail "openssl could not write the identity as a PKCS#12" "run \`/usr/bin/openssl version\` and repair the openssl installation, then rerun \`make signing-identity\`"

security import "$work/identity.p12" -k "$keychain" -P "$p12_password" -T /usr/bin/codesign >/dev/null 2>&1 ||
  fail "macOS could not import the identity into the login keychain" "unlock the login keychain and rerun \`make signing-identity\`"

security add-trusted-cert -r trustRoot -p codeSign -k "$keychain" "$work/cert.pem" >/dev/null 2>&1 ||
  fail "macOS imported the identity but did not trust it for code signing" "open Keychain Access, trust \"$identity\" for code signing, then rerun \`make signing-identity\`"

if ! valid_identity; then
  fail "macOS does not report the imported identity as valid for code signing" "remove certificates named \"$identity\" in Keychain Access and rerun \`make signing-identity\`"
fi

echo "==> Stable signing identity ready: $identity"
echo "    Future \`make bundle\` and \`make install\` builds use it; permission grants survive rebuilds on this Mac."

#!/bin/bash
# Creates a free, self-signed code-signing identity for local development.
#
# Why this exists: macOS TCC stores permission grants against a binary's
# *designated requirement*, not its bundle ID. Ad-hoc signing (`codesign -s -`)
# derives the requirement from the cdhash, which changes on every build, so
# every rebuild orphans the previous grant and the system-audio permission
# silently stops working. Signing with a stable certificate pins the requirement
# to the certificate's leaf hash instead:
#
#   designated => identifier "com.scribe.app" and certificate leaf = H"<sha1>"
#
# That hash is identical for every binary signed with this certificate, so the
# grant survives rebuilds. No Apple Developer Program membership is involved;
# this costs nothing.
#
# The identity lives in a keychain of its own, so that codesign never has to show an
# "allow access to key" dialog. Its password is made up here, is different on every Mac,
# and is kept beside your other settings, where only you can read it.
#
# The private key is generated in a scratch directory outside the repository
# and is destroyed as soon as it has been imported into the keychain. Keeping the
# key out of the repo entirely, rather than relying on .gitignore, is what makes sure
# that it is never committed.
#
# To undo everything this script does:
#   security delete-keychain scribe.keychain
#
set -euo pipefail

KEYCHAIN="${KEYCHAIN:-scribe.keychain}"
KEYCHAIN_DB="$HOME/Library/Keychains/${KEYCHAIN}-db"
PW_FILE="$HOME/Library/Application Support/Scribe Signing/$KEYCHAIN.password"
# Must match IDENTITY in Scripts/bundle.sh and Spikes/S3-ProcessTap/build-and-run.sh.
CN="${CN:-Scribe Local Signing}"

if security find-certificate -c "$CN" "$KEYCHAIN" >/dev/null 2>&1 && [ "${FORCE:-0}" != "1" ]; then
    LEAF=$(security find-certificate -c "$CN" -Z "$KEYCHAIN" 2>/dev/null | awk '/SHA-1 hash:/ {print $3; exit}')
    echo "Identity '$CN' already exists in $KEYCHAIN."
    echo "  certificate leaf SHA-1: $LEAF"
    echo "Nothing to do. Re-run with FORCE=1 to regenerate."
    echo
    echo "Regenerating mints a new key, which changes the leaf hash and thus the"
    echo "designated requirement. Every existing TCC grant for com.scribe.app is"
    echo "invalidated and has to be granted again by hand."
    exit 0
fi

mkdir -p "$(dirname "$PW_FILE")"
chmod 700 "$(dirname "$PW_FILE")"
(umask 077; openssl rand -hex 24 > "$PW_FILE")
KEYCHAIN_PW="$(cat "$PW_FILE")"

# The key is written here and nowhere else. The trap fires on success, on
# failure, and on interrupt, so the key exists on disk only for the few
# hundred milliseconds between openssl and security import.
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/scribe-cert.XXXXXX")"
chmod 700 "$STAGE"
trap 'rm -rf "$STAGE"' EXIT INT TERM

echo "==> Generating self-signed code-signing certificate"
cat > "$STAGE/openssl.cnf" <<EOF
[req]
distinguished_name = dn
prompt = no
[dn]
CN = $CN
[v3]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

openssl req -x509 -newkey rsa:2048 \
    -keyout "$STAGE/key.pem" \
    -out "$STAGE/cert.pem" \
    -days 3650 -nodes \
    -config "$STAGE/openssl.cnf" -extensions v3 >/dev/null 2>&1

# -legacy is required: the modern PKCS#12 cipher suite imports without error
# but leaves the key unusable by codesign.
openssl pkcs12 -export -legacy \
    -inkey "$STAGE/key.pem" \
    -in "$STAGE/cert.pem" \
    -out "$STAGE/identity.p12" \
    -passout "pass:$KEYCHAIN_PW" \
    -name "$CN" >/dev/null 2>&1

echo "==> Creating dedicated keychain: $KEYCHAIN"
security delete-keychain "$KEYCHAIN" 2>/dev/null || true
security create-keychain -p "$KEYCHAIN_PW" "$KEYCHAIN"
# Disable both the lock timeout and lock-on-sleep so signing never blocks.
security set-keychain-settings "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PW" "$KEYCHAIN"

echo "==> Importing identity"
security import "$STAGE/identity.p12" \
    -k "$KEYCHAIN" -P "$KEYCHAIN_PW" -A \
    -T /usr/bin/codesign -T /usr/bin/security >/dev/null

# Without this, codesign hits errSecInternalComponent (-34018) because the
# keychain wants to ask a human whether codesign may read the private key.
security set-key-partition-list \
    -S apple-tool:,apple:,codesign: \
    -s -k "$KEYCHAIN_PW" "$KEYCHAIN" >/dev/null 2>&1

# codesign resolves an identity by name against the keychain *search list*, so
# a keychain that merely exists is not enough. Append rather than replace:
# `security list-keychains -s` overwrites the whole list, and dropping
# login.keychain from it breaks unrelated tooling.
if ! security list-keychains -d user | grep -qF "$KEYCHAIN_DB"; then
    echo "==> Adding $KEYCHAIN to the keychain search list"
    EXISTING=()
    while IFS= read -r line; do
        line="${line#"${line%%[![:space:]]*}"}"   # strip leading spaces
        line="${line%\"}"; line="${line#\"}"      # strip surrounding quotes
        [ -n "$line" ] && EXISTING+=("$line")
    done < <(security list-keychains -d user)
    security list-keychains -d user -s "${EXISTING[@]}" "$KEYCHAIN_DB"
fi

rm -rf "$STAGE"
trap - EXIT INT TERM

LEAF=$(security find-certificate -c "$CN" -Z "$KEYCHAIN" | awk '/SHA-1 hash:/ {print $3; exit}')

echo
echo "Done."
echo "  keychain:            $KEYCHAIN_DB"
echo "  its password:        $PW_FILE"
echo "  common name:         $CN"
echo "  certificate leaf:    $LEAF"
echo "  private key on disk:  none (keychain only)"
echo
echo "Note: 'security find-identity -v -p codesigning' will NOT list this"
echo "identity. The -v flag filters to certificates with a valid trust chain,"
echo "which a self-signed certificate does not have, and marking it trusted"
echo "requires an interactive GUI authorisation prompt. Trust is irrelevant to"
echo "signing: codesign and TCC both key off the certificate leaf hash, not"
echo "trust. Use 'security find-identity -p codesigning' (no -v) to see it,"
echo "which is what Scripts/bundle.sh checks."

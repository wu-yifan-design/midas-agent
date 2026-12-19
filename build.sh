#!/bin/bash
# Builds Midas.app. A real .app bundle is required: macOS only grants microphone and
# speech-recognition access to bundles whose Info.plist declares why they want it.
#
# Signing, first match wins:
#   MIDAS_SIGN_ID="Developer ID Application: Your Name (TEAMID)" ./build.sh
#                       Developer ID identity + hardened runtime, ready to notarize and hand out.
#                       The certificate must already be in the keychain; the name alone is not enough.
#   CI=true ./build.sh  (GitHub Actions sets CI) or MIDAS_ADHOC=1 ./build.sh
#                       ad-hoc signature. No login keychain, no password prompt, no tccutil reset.
#   ./build.sh          self-signed "Midas Local Signing" certificate, created on first run, so
#                       permissions survive rebuilds on this Mac.
#   MIDAS_SKIP_TCC_RESET=1
#                       still creates that local certificate, but does not run tccutil reset.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP="build/Midas.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
BIN="$(swift build -c release --show-bin-path)/Midas"
if [ ! -f "$BIN" ]; then
    # Build-system layouts differ between toolchains. `head` can SIGPIPE `find`, which fails
    # the script under pipefail, so swallow that and test the path afterwards.
    BIN="$(find .build -type f -name Midas -perm -111 -not -path '*.dSYM/*' -print | head -1 || true)"
fi
[ -f "$BIN" ] || { echo "Could not find the built Midas binary under .build" >&2; exit 1; }
cp "$BIN" "$APP/Contents/MacOS/Midas"
cp "Info.plist" "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp "Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# The wordmark, the pixel "Agent" and the hand, loaded at run time by Brand.swift.
cp -R "Resources/Brand" "$APP/Contents/Resources/Brand"

sign_adhoc() {
    codesign --force --sign - "$APP"
    SIGNED_WITH="ad-hoc"
}

if [ -n "${MIDAS_SIGN_ID:-}" ]; then
    codesign --force --options runtime --timestamp \
        --entitlements Midas.entitlements --sign "$MIDAS_SIGN_ID" "$APP"
    echo
    echo "To notarize: xcrun notarytool submit build/Midas-<version>.dmg --keychain-profile <profile> --wait"
    echo "Then:        xcrun stapler staple build/Midas-<version>.dmg"
    SIGNED_WITH="$MIDAS_SIGN_ID"
elif [ -n "${CI:-}" ] || [ "${MIDAS_ADHOC:-}" = "1" ]; then
    # A runner has no login-keychain password dialog. Creating "Midas Local Signing" there can
    # hang on security import, and an ad-hoc signature is enough to produce the bundle.
    # Do not reset TCC: there is no stable identity for the next grant to stick to.
    echo "Signing ad-hoc (CI or MIDAS_ADHOC). No local certificate, no tccutil reset."
    sign_adhoc
else
    # No Developer ID: sign with a self-signed certificate kept in the login keychain.
    # macOS ties permission grants to the signature. An ad-hoc signature changes on every build,
    # which is why earlier versions kept losing Accessibility. A fixed certificate does not change.
    LOCAL_ID="Midas Local Signing"
    if ! security find-certificate -c "$LOCAL_ID" >/dev/null 2>&1; then
        echo "Creating the local signing certificate \"$LOCAL_ID\" (one time)..."
        TMP="$(mktemp -d)"
        cat > "$TMP/cert.conf" <<CONF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $LOCAL_ID
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CONF
        # /usr/bin/openssl is LibreSSL, whose .p12 files the keychain can read.
        if /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
                -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.conf" >/dev/null 2>&1 \
            && /usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
                -name "$LOCAL_ID" -out "$TMP/identity.p12" -passout pass:midas >/dev/null 2>&1 \
            && security import "$TMP/identity.p12" -k "$HOME/Library/Keychains/login.keychain-db" \
                -P midas -T /usr/bin/codesign >/dev/null 2>&1; then
            # Grants left over from ad-hoc builds no longer match anything. Clear them so the
            # next grant is recorded against the new, stable signature. Skip this on a machine
            # where the reset was explicitly turned off.
            if [ "${MIDAS_SKIP_TCC_RESET:-}" = "1" ]; then
                echo "Skipping tccutil reset (MIDAS_SKIP_TCC_RESET)."
            else
                tccutil reset All com.midas.prototype >/dev/null 2>&1 || true
            fi
            NEW_IDENTITY=1
        else
            echo "Could not create the certificate; falling back to ad-hoc signing." >&2
        fi
        rm -rf "$TMP"
    fi
    # The first use asks for your login password: choose "Always Allow".
    if codesign --force --sign "$LOCAL_ID" "$APP" 2>/dev/null; then
        SIGNED_WITH="$LOCAL_ID"
    else
        sign_adhoc
    fi
fi

# Disk image with a drag-to-Applications layout.
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
DMG="build/Midas-$VERSION.dmg"
STAGE="build/dmg"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
# GitHub-hosted Macs occasionally fail the first hdiutil create with "Resource busy".
if ! hdiutil create -volname "Midas $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG"; then
    echo "hdiutil failed; retrying once..." >&2
    sleep 2
    hdiutil create -volname "Midas $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
fi
rm -rf "$STAGE"
if [ -n "${MIDAS_SIGN_ID:-}" ]; then
    codesign --force --timestamp --sign "$MIDAS_SIGN_ID" "$DMG"
fi

echo
echo "Built $APP"
echo "Built $DMG"
echo "Signed with: $SIGNED_WITH"
if [ "$SIGNED_WITH" = "ad-hoc" ]; then
    echo "Ad-hoc signature: macOS will forget Midas's permissions on the next rebuild."
elif [ -n "${NEW_IDENTITY:-}" ]; then
    echo "New signing identity: grant the permissions once more in Midas Setup."
    echo "From now on they survive rebuilds."
fi
echo "Run it with: open $APP"

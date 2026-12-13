#!/bin/zsh
# Sign DiskDiary.app with a personal certificate kept in your keychain.
# Usage: gui/sign-local.sh APP
#
# The certificate ("diskdiary local signing 2") is created on the first run
# and only lives on this Mac. It is self-signed: no Apple account, no name.
# Signing every build with the same certificate keeps the app's identity
# stable, so permissions such as Full Disk Access survive updates (an
# ad-hoc signed app looks like a new app after every build).
#
# DISKDIARY_SIGN_KEYCHAIN=FILE uses another keychain (for tests).

emulate -R zsh
setopt err_exit pipe_fail no_unset

# The "2" marks identities whose private key was imported non-extractable
# and with an empty list of trusted applications (see the import below).
# Earlier versions imported the key without -x and without -T: Apple's
# default ACL for an imported key (SecImportExport.h: "the default ACL will
# be used"; SecAccess.h: a NULL trusted list "defaults to (just) the
# application creating the item") trusts /usr/bin/security itself, so any
# program could run `security export` or `security cms -S` to use that key
# without a prompt. Such a key can't be repaired from here, so a new
# identity is made instead.
readonly NAME="diskdiary local signing 2"
readonly OLD_NAME="diskdiary local signing"
readonly APP=${1:?usage: sign-local.sh APP}
[[ -d $APP ]] || { print -u2 "sign-local: no app at $APP"; exit 1; }
# The diskdiary command inside the app, for use in Terminal. It keeps the
# ad-hoc signature build-app.sh gave it: it holds no permissions of its own
# (the app and its agents run the engine inside DiskDiary itself), and the
# app's signature seals it, so changing it breaks the app's signature.
# Signing it with the key too cost two more password prompts per install.
readonly CLI=$APP/Contents/Resources/diskdiary
[[ -f $CLI ]] || { print -u2 "sign-local: no diskdiary command at $CLI"; exit 1; }

local -a kc=()
[[ -n ${DISKDIARY_SIGN_KEYCHAIN-} ]] && kc=( "$DISKDIARY_SIGN_KEYCHAIN" )

# SHA-1 of the certificate whose label is exactly $1, if the keychain has
# it. `find-certificate -c` matches any name that contains the string, so
# the label is compared here: "diskdiary local signing" must not find
# "diskdiary local signing 2", nor the other way round.
cert_hash() {
  security find-certificate -a -Z -c "$1" $kc 2>/dev/null |
    awk -v want="\"labl\"<blob>=\"$1\"" '
      /^SHA-1 hash:/ { h = $3 }
      { sub(/^[ \t]+/, "") }
      $0 == want && h != "" { print h; exit }'
}

hash=$(cert_hash "$NAME")
if [[ -z $hash ]]; then
  print "creating the signing certificate \"$NAME\" in your keychain..."
  tmp=$(mktemp -d)
  trap 'rm -rf -- "$tmp"' EXIT
  cat > "$tmp/req.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF
  # /usr/bin/openssl (LibreSSL) writes a PKCS#12 file that `security` reads.
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 \
    -config "$tmp/req.cnf" -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
    -name "$NAME" -passout pass:diskdiary -out "$tmp/id.p12"
  # A program that could sign with this key silently could pass itself off
  # as DiskDiary and inherit its Full Disk Access. So:
  # -x     the private key can never be exported from the keychain again
  #        (not even by `security export`, whatever its ACL says);
  # -T ""  an empty list of trusted applications: every program, codesign
  #        and /usr/bin/security included, must be confirmed by the user.
  #        Without any -T, `security import` leaves the default ACL, which
  #        trusts the importing program (/usr/bin/security) without asking;
  #        an empty -T is how `security` spells "no application" (man
  #        security, add-generic-password: "remove this default access by
  #        explicitly specifying an empty app pathname: -T \"\"").
  # The partition list is left as macOS sets it: it only narrows who may
  # use the key, and with no trusted application nobody uses it unasked.
  security import "$tmp/id.p12" -P diskdiary -x -T "" ${kc:+-k} $kc >/dev/null
  rm -f -- "$tmp/key.pem" "$tmp/id.p12"
  hash=$(cert_hash "$NAME")
  [[ -n $hash ]] || { print -u2 "sign-local: the certificate was not imported"; exit 1; }
fi

# An identity made by earlier versions is no longer used, but its key may still be
# usable by other programs without a prompt. It is not deleted here (it is
# the user's keychain), only pointed out.
old=$(cert_hash "$OLD_NAME")
if [[ -n $old ]]; then
  print -u2 "sign-local: the old certificate \"$OLD_NAME\" is no longer used and other programs may sign with it unasked; delete it with: security delete-identity -Z $old${kc:+ $kc}  (DiskDiary now has a new signature, so macOS will ask again for Full Disk Access: remove the old DiskDiary entry in System Settings > Privacy & Security > Full Disk Access and turn it on again)"
fi

# Signing asks for your login password to let codesign use the key: choose
# "Allow", not "Always Allow", so no other program can use it unasked.
# macOS asks twice for one signature (measured on macOS 26), so only the
# app is signed with the key.
print "signing the app: macOS asks twice for your login password to let codesign use the key."
print "This is expected. Enter it and choose \"Allow\" (not \"Always Allow\") both times."
codesign --verify --strict "$CLI" || { print -u2 "sign-local: $CLI is not signed (build it with build-app.sh)"; exit 1; }
sign() {
  codesign --force --sign "$hash" --options runtime --timestamp=none "$APP"
}
if (( ${#kc} )); then
  # codesign only finds identities in the keychain search list.
  saved=( ${(f)"$(security list-keychains -d user | tr -d ' "')"} )
  security list-keychains -d user -s $saved $kc
  sign || rc=$?
  security list-keychains -d user -s $saved
  (( ${rc:-0} == 0 )) || exit $rc
else
  sign
fi
codesign --verify --strict --deep "$APP"
print "signed $APP with \"$NAME\""

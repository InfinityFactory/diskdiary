#!/bin/zsh
# Sign DiskDiary.app with a personal certificate kept in your keychain.
# Usage: gui/sign-local.sh APP
#
# The certificate ("diskdiary local signing") is created on the first run
# and only lives on this Mac. It is self-signed: no Apple account, no name.
# Signing every build with the same certificate keeps the app's identity
# stable, so permissions such as Full Disk Access survive updates (an
# ad-hoc signed app looks like a new app after every build).
#
# DISKDIARY_SIGN_KEYCHAIN=FILE uses another keychain (for tests).

emulate -R zsh
setopt err_exit pipe_fail no_unset

readonly NAME="diskdiary local signing"
readonly APP=${1:?usage: sign-local.sh APP}
[[ -d $APP ]] || { print -u2 "sign-local: no app at $APP"; exit 1; }

local -a kc=()
[[ -n ${DISKDIARY_SIGN_KEYCHAIN-} ]] && kc=( "$DISKDIARY_SIGN_KEYCHAIN" )

# SHA-1 of our certificate, if the keychain already has it.
cert_hash() {
  security find-certificate -a -Z -c "$NAME" $kc 2>/dev/null |
    awk '/^SHA-1 hash:/ { print $3; exit }'
}

hash=$(cert_hash)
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
  # No -T: no program may use the key without asking. A program that could
  # sign with it silently could pass itself off as DiskDiary and inherit
  # its Full Disk Access.
  security import "$tmp/id.p12" -P diskdiary ${kc:+-k} $kc >/dev/null
  hash=$(cert_hash)
  [[ -n $hash ]] || { print -u2 "sign-local: the certificate was not imported"; exit 1; }
fi

# Signing asks for your login password to let codesign use the key: choose
# "Allow", not "Always Allow", so no other program can use it unasked.
if (( ${#kc} )); then
  # codesign only finds identities in the keychain search list.
  saved=( ${(f)"$(security list-keychains -d user | tr -d ' "')"} )
  security list-keychains -d user -s $saved $kc
  codesign --force --sign "$hash" --options runtime --timestamp=none "$APP" || rc=$?
  security list-keychains -d user -s $saved
  (( ${rc:-0} == 0 )) || exit $rc
else
  codesign --force --sign "$hash" --options runtime --timestamp=none "$APP"
fi
codesign --verify "$APP"
print "signed $APP with \"$NAME\""

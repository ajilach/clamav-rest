#!/bin/sh
# Removes distrusted root CAs from a PEM CA bundle: every emSign root (eMudhra) and
# "AAA Certificate Services" (Comodo/Sectigo).
# Alpine writes no certificate names into its bundle, so each certificate is matched by
# the commonName of its subject. Needs openssl.
#
#   remove-distrusted-roots.sh [BUNDLE]   filter BUNDLE in place (default: system bundle),
#                                         then check it and /etc/ssl/certs
#   remove-distrusted-roots.sh --check FILE...
#                                         exit 1 if any FILE still holds a distrusted root
set -eu

BLOCKED_CN='^(emSign .*|AAA Certificate Services)$'
SYSTEM_BUNDLE=/etc/ssl/certs/ca-certificates.crt

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The functions run inside "if", where set -e does not apply: they exit on errors
# themselves, so that a certificate that cannot be read never counts as trusted.
fail() {
  echo "$*" >&2
  exit 1
}

# split FILE DIR: writes each certificate of FILE to DIR/NNNN.pem, in bundle order
split() {
  mkdir -p "$2" || fail "cannot create $2"
  awk -v dir="$2" '
    /-----BEGIN CERTIFICATE-----/ { n++; f = sprintf("%s/%04d.pem", dir, n); inside = 1 }
    inside { print > f }
    /-----END CERTIFICATE-----/ { close(f); inside = 0 }
  ' "$1" || fail "cannot split $1"
  expected=$(grep -c -e '-----BEGIN CERTIFICATE-----' "$1" || true)
  actual=$(find "$2" -name '*.pem' | wc -l)
  [ "$expected" -eq "$actual" ] || fail "$1: found $actual of $expected certificates"
}

common_name() {
  subject=$(openssl x509 -noout -subject -nameopt multiline -in "$1") \
    || fail "cannot read certificate $1"
  printf '%s\n' "$subject" | sed -n 's/^ *commonName *= *//p'
}

describe() {
  printf '%s (%s)\n' \
    "$(openssl x509 -noout -subject -nameopt oneline -in "$1" | sed 's/^subject= *//')" \
    "$(openssl x509 -noout -fingerprint -sha256 -in "$1" | sed 's/^.*=//')"
}

is_blocked() {
  cn=$(common_name "$1") || exit 1
  printf '%s\n' "$cn" | grep -E -q "$BLOCKED_CN"
}

# check FILE...: prints every distrusted root found, returns 1 if there was one
check() {
  found=0
  i=0
  for file in "$@"; do
    i=$((i + 1))
    dir="$work/check-$i"
    split "$file" "$dir"
    for cert in "$dir"/*.pem; do
      [ -e "$cert" ] || continue
      if is_blocked "$cert"; then
        echo "distrusted root still in $file: $(describe "$cert")" >&2
        found=1
      fi
    done
  done
  return "$found"
}

if [ "${1:-}" = "--check" ]; then
  shift
  [ "$#" -gt 0 ] || { echo "usage: $0 --check FILE..." >&2; exit 2; }
  if ! check "$@"; then
    exit 1
  fi
  echo "no distrusted roots in: $*"
  exit 0
fi

bundle=${1:-$SYSTEM_BUNDLE}
split "$bundle" "$work/in"

kept=0
removed=0
: > "$work/bundle.pem"
for cert in "$work"/in/*.pem; do
  [ -e "$cert" ] || continue
  if is_blocked "$cert"; then
    echo "removing $(describe "$cert")"
    removed=$((removed + 1))
  else
    cat "$cert" >> "$work/bundle.pem"
    kept=$((kept + 1))
  fi
done

if [ "$kept" -eq 0 ]; then
  echo "refusing to write an empty CA bundle to $bundle" >&2
  exit 1
fi

# rewrite in place so that links to the bundle (/etc/ssl/cert.pem) keep working
cat "$work/bundle.pem" > "$bundle"
echo "$bundle: kept $kept, removed $removed"

# Go and OpenSSL also load every file in /etc/ssl/certs, not only the bundle
targets="$bundle"
if [ "$bundle" = "$SYSTEM_BUNDLE" ]; then
  targets=$(find /etc/ssl/certs -type f -o -type l | sort)
fi
# shellcheck disable=SC2086 # one path per word, none contains spaces
if ! check $targets; then
  exit 1
fi
echo "no distrusted roots in: $(echo $targets)"

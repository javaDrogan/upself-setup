#!/bin/sh
set -eu
umask 077
host=${HOST_IP:-127.0.0.1}
out=${1:-/certs}
mkdir -p "$out"
config=$(mktemp "$out/ssl.XXXXXX")
trap 'rm -f "$config"' EXIT
printf '[req]\ndistinguished_name=dn\nx509_extensions=san\n[dn]\n[san]\nsubjectAltName=IP:%s,DNS:localhost\n' "$host" > "$config"
openssl req -x509 -nodes -newkey rsa:2048 -sha256 -days 825 -config "$config" \
    -subj "/CN=$host" -keyout "$out/private.key" -out "$out/private.crt"
chmod 644 "$out/private.crt"

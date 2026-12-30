#!/usr/bin/env bash
# Start MinIO on a temporary directory and check kura against it.
# Usage: check-server.sh [http|https] [interpreter|native]
# MINIO names the server executable.
set -euo pipefail
cd "$(dirname "$0")/.."
scheme=${1:-http}
mode=${2:-interpreter}
app=examples/files
minio=${MINIO:-minio}
tmp=$(mktemp -d)
server=
finish() {
  if [[ -n $server ]]; then kill "$server"; wait "$server" || true; fi
  rm -rf "$tmp"
}
trap finish EXIT

port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
address=127.0.0.1:$port
mkdir -p "$tmp/data" "$tmp/certs" "$tmp/files"
tls='[]'
curl=(curl -sS --noproxy '*' --max-time 20)
case $scheme in
  http) ;;
  https)
    names=subjectAltName=DNS:localhost,DNS:s3.test,DNS:kura-check.s3.test
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 2 -subj /CN=kura-check \
      -addext "$names" -addext basicConstraints=critical,CA:FALSE \
      -keyout "$tmp/certs/private.key" -out "$tmp/certs/public.crt" 2>"$tmp/openssl.log"
    curl+=(--cacert "$tmp/certs/public.crt")
    tls=$(openssl x509 -in "$tmp/certs/public.crt" -outform DER | python3 -c '
import json, sys
der, address = list(sys.stdin.buffer.read()), sys.argv[1]
print(json.dumps([{"name": n, "address": address, "ca_der": der} for n in ("localhost", "kura-check.s3.test")]))' "$address")
    ;;
  *) echo "usage: $0 [http|https] [interpreter|native]" >&2; exit 2 ;;
esac

export KURA_ACCESS_KEY=kura-check KURA_SECRET_KEY=disposable/check+key KURA_BUCKET=kura-check KURA_REGION=us-east-1
export KURA_ENDPOINT=$scheme://localhost:$port
MINIO_ROOT_USER=$KURA_ACCESS_KEY MINIO_ROOT_PASSWORD=$KURA_SECRET_KEY MINIO_DOMAIN=s3.test MINIO_BROWSER=off \
  "$minio" server "$tmp/data" --address "$address" --certs-dir "$tmp/certs" >"$tmp/minio.log" 2>&1 &
server=$!
# The server answers 503 until it is ready. curl signs on its own.
create() {
  "${curl[@]}" -f -X PUT --aws-sigv4 "aws:amz:$KURA_REGION:s3" --user "$KURA_ACCESS_KEY:$KURA_SECRET_KEY" "$KURA_ENDPOINT/$KURA_BUCKET"
}
for _ in $(seq 100); do
  if create 2>/dev/null; then break; fi
  kill -0 "$server"
  sleep 0.2
done

cat >"$tmp/policy.json" <<JSON
{
  "dns": ["localhost"],
  "network": ["$address"],
  "tls": $tls,
  "clock": true,
  "environment": ["KURA_ACCESS_KEY", "KURA_SECRET_KEY", "KURA_BUCKET", "KURA_REGION", "KURA_ENDPOINT", "KURA_ADDRESS", "KURA_VIRTUAL_HOST"],
  "files": {"root": "$tmp/files", "allow": ["read", "create"]},
  "file_limit": 67108864
}
JSON
case $mode in
  interpreter) run() { shiki run "$app" --locked --policy "$tmp/policy.json" -- "$@"; } ;;
  native)
    shiki build "$app" --locked --target native -o "$tmp/kura-files"
    run() { "$tmp/kura-files" --policy "$tmp/policy.json" -- "$@"; }
    ;;
  *) echo "usage: $0 [http|https] [interpreter|native]" >&2; exit 2 ;;
esac

expect() {
  if [[ $2 != "$3" ]]; then
    printf '%s: unexpected result: %s\nexpected: %s\nactual: %s\n' "$scheme" "$1" "$2" "$3" >&2
    exit 1
  fi
}
status() { "${curl[@]}" -o "$tmp/reply" -w '%{http_code}' "$@"; }

run verify
KURA_SECRET_KEY=wrong run verify-denied
if [[ $scheme == https ]]; then
  KURA_VIRTUAL_HOST=true KURA_ENDPOINT=$scheme://s3.test:$port KURA_ADDRESS=$address run verify
fi

# A body that does not fit the buffers of the connection.
head -c 20000000 /dev/urandom >"$tmp/files/big.bin"
run upload big.bin 'backup/big 1.bin' application/octet-stream
run download 'backup/big 1.bin' copy.bin
cmp "$tmp/files/big.bin" "$tmp/files/copy.bin"
expect 'list' $'20000000\tbackup/big 1.bin' "$(run list backup/)"

# Presigned URLs are used by a client without credentials.
printf 'hello' >"$tmp/hello"
link=$(run upload-url 'shared/雪.txt' 600 text/plain)
expect 'wrong content type' 403 "$(status -T "$tmp/hello" -H 'content-type: text/html' "$link")"
expect 'presigned upload' 200 "$(status -T "$tmp/hello" -H 'content-type: text/plain' "$link")"
link=$(run download-url 'shared/雪.txt' 600)
expect 'presigned download' 200 "$(status "$link")"
expect 'downloaded text' hello "$(cat "$tmp/reply")"
expect 'changed key' 403 "$(status "${link/shared/other}")"
link=$(run download-url 'shared/雪.txt' 1)
sleep 2.1
expect 'expired link' 403 "$(status "$link")"
run delete 'shared/雪.txt'
expect 'deleted' '' "$(run list shared/)"
echo "$scheme $mode OK"

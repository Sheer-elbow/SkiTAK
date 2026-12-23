#!/usr/bin/env bash
# Run after OTS initialises its persistent CA. Only the streaming PEM changes.
set -euo pipefail
host=${1:?Supply the public DNS name}
[[ $host =~ ^[a-z0-9][a-z0-9.-]*[.][a-z]+$ && $host != *..* && ${#host} -le 64 ]] || exit 2
ca=/data/opentakserver/ca
handler=skitak-eud-handler
docker inspect "$handler" >/dev/null
result=$(docker exec -i -w "$ca" skitak-ots sh -es -- "$host" <<'SH'
umask 077
host=$1
d=certs/opentakserver
f=$d/opentakserver.pem
if openssl verify -CAfile ca.pem -purpose sslserver -verify_hostname "$host" "$f" >/dev/null 2>&1 &&
   openssl x509 -in "$f" -checkend 2592000 -noout >/dev/null; then
    echo current
    exit 0
fi
openssl x509 -in ca.pem -checkend 31536000 -noout >&2
t=$(mktemp -d "$d/renew.XXXXXX")
cp -p "$f" "$t/previous.pem"
echo "Backup $t/previous.pem" >&2
printf '%s\n' "subjectAltName=DNS:$host,DNS:opentakserver" \
    'basicConstraints=critical,CA:FALSE' 'keyUsage=critical,digitalSignature,keyEncipherment' \
    'extendedKeyUsage=serverAuth' > "$t/ext"
openssl req -new -key "$d/opentakserver.nopass.key" -subj "/CN=$host" -out "$t/server.csr"
pass=$(python -c 'import os,yaml; print(os.getenv("OTS_CA_PASSWORD") or yaml.safe_load(open("../config.yml")).get("OTS_CA_PASSWORD","atakatak"))')
serial=$(openssl rand -hex 16)
CAPASS="$pass" openssl x509 -req -in "$t/server.csr" -CA ca.pem -CAkey ca-do-not-share.key \
    -passin env:CAPASS -set_serial "0x$serial" -days 365 -sha256 -extfile "$t/ext" -out "$t/new.pem"
unset pass
cat ca.pem >> "$t/new.pem"
for name in "$host" opentakserver; do
    openssl verify -CAfile ca.pem -purpose sslserver -verify_hostname "$name" "$t/new.pem" >&2
done
chmod 644 "$t/new.pem"
mv "$t/new.pem" "$f"
echo "$t"
SH
)
if [[ $result != current ]]; then
    docker restart "$handler"
fi
# Read the presented leaf without using any skier credentials.
for attempt in {1..20}; do
    if docker exec -w "$ca" "$handler" sh -ec '
        timeout 4 openssl s_client -connect 127.0.0.1:8089 -servername "$1" </dev/null 2>/dev/null |
        openssl x509 -outform PEM | openssl verify -CAfile ca.pem -purpose sslserver -verify_hostname "$1"
    ' sh "$host" 2>/dev/null; then
        echo "Verified $host on port 8089"
        exit 0
    fi
    sleep 2
done
echo "Live check failed. Check the streaming logs and backup before retrying." >&2
exit 1

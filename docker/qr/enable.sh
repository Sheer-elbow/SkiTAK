#!/usr/bin/env bash
# Run on the SkiTAK Docker host. Only the enrolment proxy is recreated.
set -euo pipefail
host=${1:?Supply the public DNS name}
[[ $host =~ ^[a-z0-9][a-z0-9.-]*[.][a-z]+$ && $host != *..* ]] || exit 2
name=skitak-enrolment
dir=/etc/skitak-enrolment
cert=/etc/letsencrypt/live/$host
command -v qrencode >/dev/null || { echo 'Install qrencode first'; exit 1; }
openssl x509 -in "$cert/fullchain.pem" -checkend 0 -noout
openssl x509 -in "$cert/fullchain.pem" -noout -checkhost "$host" | grep -F 'does match'
test -s "$cert/privkey.pem"
network=$(docker inspect skitak-ots -f '{{range $n, $_ := .NetworkSettings.Networks}}{{println $n}}{{end}}')
[[ $network =~ ^[a-zA-Z0-9_.-]+$ ]] || { echo 'Expected one OTS network'; exit 1; }
web=$(docker inspect skitak-nginx -f '{{range .Mounts}}{{if eq .Destination "/var/www/dashboard"}}{{.Source}}{{end}}{{end}}')
test -f "$web/index.html"
image=$(docker inspect skitak-nginx -f '{{.Image}}')
install -d -m 755 "$dir"
tmp=$(mktemp -d "$dir/stage.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/default.conf" <<EOF
limit_req_zone \$binary_remote_addr zone=enrol:1m rate=20r/m;
server {
    listen 8446 ssl;
    server_name $host;
    ssl_certificate $cert/fullchain.pem;
    ssl_certificate_key $cert/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    access_log off;
    client_max_body_size 64k;
    limit_req zone=enrol burst=15 nodelay;
    limit_req_status 429;
    resolver 127.0.0.11 valid=15s;
    set \$ots http://opentakserver:8081;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto https;
    proxy_set_header X-Forwarded-For \$remote_addr;
    proxy_set_header X-Real-IP \$remote_addr;
    proxy_set_header Cookie "";
    location = /Marti/api/tls/config {
        limit_except GET { deny all; }
        proxy_pass \$ots;
    }
    location ~ ^/Marti/api/tls/signClient(/v2|/)?$ {
        limit_except POST { deny all; }
        proxy_pass \$ots;
    }
    location / { return 404; }
}
EOF
qrencode -s 10 -m 4 -l M -o "$tmp/itak.png" "SkiTAK,$host,8089,SSL"
args=(--network "$network" --mount "type=bind,src=$cert,dst=$cert,readonly"
      --mount "type=bind,src=/etc/letsencrypt/archive/$host,dst=/etc/letsencrypt/archive/$host,readonly")
start() {
    docker run -d --name "$1" "${args[@]}" -p "$2" \
      -v "$3:/etc/nginx/conf.d/default.conf:ro" "$image"
}
check() {
    local port=$1 base="https://$host:$1" code
    local -a c=(curl --noproxy '*' --max-time 8 --resolve "$host:$port:127.0.0.1" -sS)
    "${c[@]}" --retry 5 --retry-all-errors --retry-delay 1 -f "$base/Marti/api/tls/config" | grep -q certificateConfig || return 1
    code=$("${c[@]}" -o /dev/null -w '%{http_code}' -X POST "$base/Marti/api/tls/signClient/v2") || return 1
    [[ $code == 401 ]] || { echo "Signing returned $code instead of 401"; return 1; }
    [[ $("${c[@]}" -o /dev/null -w '%{http_code}' "$base/api/me") == 404 ]]
}
probe=$name-test-$$
start "$probe" 127.0.0.1::8446 "$tmp/default.conf"
trap 'docker rm -f "$probe" >/dev/null 2>&1 || true; rm -rf "$tmp"' EXIT
port=$(docker port "$probe" 8446/tcp | cut -d: -f2)
check "$port"
docker rm -f "$probe" >/dev/null
trap 'rm -rf "$tmp"' EXIT
previous=
if docker container inspect "$name" >/dev/null 2>&1; then
    previous=$name-old-$$
    docker rename "$name" "$previous"
    docker stop "$previous"
fi
file="$dir/$(date +%s)-$$.conf"
install -m 644 "$tmp/default.conf" "$file"
if ! start "$name" 8446:8446 "$file" || ! check 8446; then
    docker rm -f "$name" || true
    if [[ -n $previous ]]; then docker rename "$previous" "$name"; docker start "$name"; fi
    exit 1
fi
docker update --restart unless-stopped "$name"
if [[ -n $previous ]]; then docker rm "$previous"; fi
install -m 644 "$tmp/itak.png" "$web/itak.png"
install -d /etc/letsencrypt/renewal-hooks/deploy
cat > /etc/letsencrypt/renewal-hooks/deploy/skitak-enrolment <<'HOOK'
#!/bin/sh
docker restart skitak-enrolment
HOOK
chmod 755 /etc/letsencrypt/renewal-hooks/deploy/skitak-enrolment
curl --noproxy '*' --resolve "$host:443:127.0.0.1" -fsS --max-time 10 "https://$host/itak.png" | cmp - "$tmp/itak.png"
echo "Local checks passed. Verify externally and scan https://$host/itak.png in iTAK."

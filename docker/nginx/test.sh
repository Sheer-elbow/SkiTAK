#!/usr/bin/env bash
# Run check.sh against the real website config, with a stand-in for the server.
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d); net=skitak-test-$$
trap 'docker rm -f $net-web $net-ots >/dev/null 2>&1; docker network rm $net >/dev/null; rm -rf "$tmp"' EXIT

openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=test \
    -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
mkdir "$tmp/site"; echo app > "$tmp/site/index.html"; echo qr > "$tmp/site/itak.png"
# Like OTS: only an administrator can read /api/plugins. Everything else answers
# anyone, so the website is all that stands in the way.
cat > "$tmp/ots.conf" <<'CONF'
server {
    listen 8081; listen 8500;
    location = /api/plugins { if ($cookie_session != admin) { return 403; } return 200; }
    location / { return 200 data; }
}
CONF
chmod -R a+rX "$tmp"

docker network create $net >/dev/null
docker run -d --name $net-ots --network $net --network-alias opentakserver \
    --network-alias mbtileserver -v "$tmp/ots.conf:/etc/nginx/conf.d/default.conf:ro" \
    nginx:1.27-alpine >/dev/null
docker run -d --name $net-web --network $net -p 127.0.0.1::443 \
    -e SERVER_HOSTNAME=localhost -e TLS_CERT=/tls/cert.pem -e TLS_KEY=/tls/key.pem \
    -v "$tmp:/tls:ro" -v "$tmp/site:/var/www/dashboard:ro" \
    -v "$PWD/entrypoint.sh:/entrypoint.sh:ro" \
    -v "$PWD/options-ssl.conf:/etc/nginx/options-ssl.conf:ro" \
    -v "$PWD/skitak.conf.template:/etc/nginx/templates/skitak.conf.template:ro" \
    --entrypoint sh nginx:1.27-alpine /entrypoint.sh >/dev/null
site=https://localhost:$(docker port $net-web 443/tcp | cut -d: -f2)
curl -sk --retry 10 --retry-all-errors --retry-delay 1 -o /dev/null "$site/" \
    || { docker logs $net-web; exit 1; }

bash check.sh "$site" -k
for path in /api/eud /api/me /tiles/services /socket.io/ /itak.png; do
    curl -skf -o /dev/null -b session=admin "$site$path" \
        || { echo "FAILED: an administrator can't open $path"; exit 1; }
    ! curl -skf -o /dev/null -b session=someone "$site$path" \
        || { echo "FAILED: any account can open $path"; exit 1; }
done
curl -skf -b session=admin -d x=1 "$site/api/skitak/clients" | grep -q data
echo "Administrators can use everything, other accounts can't."

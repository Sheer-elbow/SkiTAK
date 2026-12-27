#!/bin/sh
set -e

# Substitute only our env vars into the nginx config template.
# Passing an explicit variable list prevents envsubst from mangling
# nginx's own $host, $uri, $1, etc.
ots=/etc/skitak/ots/ca/certs/opentakserver
export TLS_CERT="${TLS_CERT:-$ots/opentakserver.pem}"
export TLS_KEY="${TLS_KEY:-$ots/opentakserver.nopass.key}"

envsubst '${OS_MAPS_API_KEY} ${SERVER_HOSTNAME} ${TLS_CERT} ${TLS_KEY}' \
    < /etc/nginx/templates/skitak.conf.template \
    > /etc/nginx/conf.d/skitak.conf

# The image's stock site would otherwise answer port 80 for the real hostname
rm -f /etc/nginx/conf.d/default.conf

exec nginx -g 'daemon off;'

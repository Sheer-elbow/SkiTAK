#!/usr/bin/env bash
# Check that a website shows nothing without an administrator sign-in.
#   bash docker/nginx/check.sh https://your-domain [extra curl options]
set -uo pipefail
site=$1; shift
failed=0
expect() {  # expect <statuses> <path> [curl options]
    local want=$1 path=$2 got; shift 2
    got=$(curl -s -m 10 -o /dev/null -w '%{http_code}' --path-as-is "$@" "$site$path")
    [[ " $want " == *" $got "* ]] || { echo "FAILED: $path gave $got, wanted $want"; failed=1; }
}
invite=$(printf 'a%.0s' {1..43})

for path in /api/ /api/eud /api/me /api/health /api/connection /api/truststore /api/language \
            /api/skitak/health /api/skitak/clients /api//eud /api/skitak/enroll/../clients \
            /api/skitak/enroll/..%2fclients /join/..%2fapi/eud /tiles/services \
            /os-tiles/1/1/1.png /itak.png "/socket.io/?EIO=4&transport=polling" /_administrator; do
    expect "401 403 404" "$path" "$@"
done
expect "401 403" /api/skitak/clients "$@" -X POST
expect "403 405" /api/login "$@"
for path in /Marti/api/contacts/all /marti/api/contacts/all //Marti/api/contacts/all \
            /%4darti/api/contacts/all /api/..%2fMarti/api/contacts/all; do
    expect 404 "$path" "$@"
done

# Signing in and joining still have to work
expect 200 / "$@"
expect 200 /join/$invite "$@"
expect "200 410" /api/skitak/enroll/$invite "$@"
expect "200 400" /api/login "$@" -X POST -H 'Content-Type: application/json' -d '{}'

((failed)) || echo "Nothing is open without a sign-in, apart from signing in and joining."
exit $failed

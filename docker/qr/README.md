# QR enrolment for a running SkiTAK deployment

Use this optional add-on with OpenTAKServer 1.8.4, a working HTTPS dashboard, public DNS pointing directly at the Docker host, and the standard skitak-ots and skitak-nginx containers. The OTS network must resolve opentakserver. The dashboard must serve static files from its mounted dist directory. The certificate should be in /etc/letsencrypt/live/HOST with its matching archive directory. Verify streaming on TCP 8089. Allow inbound TCP 8446 in the provider firewall for enrolment. Docker port publishing can bypass UFW.

Run from the repository root on Ubuntu as root, substituting your hostname.

```sh
apt-get update && apt-get install -y qrencode
bash docker/qr/streaming-cert.sh tak.example.org
bash docker/qr/enable.sh tak.example.org
```

The installer uses the running Nginx image and creates a separate container. It tests the public certificate chain, configuration XML, anonymous signing rejection and unrelated path rejection on loopback before publishing. It installs a Certbot deploy hook and checks the dashboard image. Rerun after rebuilding the dashboard, replacing the OTS network or updating the proxy image. It does not create users, configure Cloudflare, open cloud firewall rules or alter the existing Compose files.

## Verify from another network

```sh
host=tak.example.org
curl -fsS "https://$host:8446/Marti/api/tls/config" | grep certificateConfig
curl -sS -o /dev/null -w '%{http_code}\\n' -X POST "https://$host:8446/Marti/api/tls/signClient/v2"
```

Expect XML then HTTP 401. Stop if either check fails. Never bypass certificate errors. Verify the host in the phone prompt before signing in.

## iPhone

Open https://tak.example.org/itak.png on another screen. In iTAK use Settings → Network → Servers → + → Scan QR. Enter an individual OTS username and password. Confirm Connected, then check a test position on the intended team. This shared code contains only the label, host, port and SSL mode.

## Android

On a trusted computer with Python 3 and qrencode, run the following for an existing skier account. Use a private terminal with enough room for the QR. The command asks for that skier's password and requests a one-use token valid for ten minutes. Generating another may invalidate an earlier code. Keep the terminal and its scrollback private.

```sh
python3 docker/qr/android.py tak.example.org skier1
```

Scan the personal QR with a TAK-compatible scanner and open the enrolment URI in ATAK. Confirm Connected and verify team visibility. Do not publish a screenshot.

## Access and rollback

Use separate non-admin accounts. Native OTS enrolment bypasses the SkiTAK invite flow. It does not assign a SkiTAK session, create an invite record or guarantee team isolation. Verify group permissions before sharing locations. Revoking access may require revoking issued certificates.

To remove this add-on, remove the provider firewall rule you added, then run as root on the Docker host.

```sh
docker rm -f skitak-enrolment
rm -f /etc/letsencrypt/renewal-hooks/deploy/skitak-enrolment
web=$(docker inspect skitak-nginx -f '{{range .Mounts}}{{if eq .Destination "/var/www/dashboard"}}{{.Source}}{{end}}{{end}}')
test -n "$web" && rm -f "$web/itak.png"
```

This leaves the dashboard, issued certificates and existing streaming service intact.

## Streaming certificate maintenance

Run the streaming script after the shared OTS volume has been initialised, including after a fresh deployment. Keep that volume across upgrades. The script signs a one-year server certificate with the existing OTS CA and reuses the server key. The certificate covers both the supplied DNS name and opentakserver. The script restarts only skitak-eud-handler when replacing the PEM and checks the live certificate on port 8089. A probe without client credentials can produce a local handshake warning. Confirm a phone also stays connected.

Rerun the streaming command monthly to renew within 30 days of expiry. Scheduling is manual. The HTTPS certificate used for enrolment renews separately.

If a replacement fails the live check, inspect the listener logs. To roll back, substitute the printed relative backup path in the command below and restart the handler.

```sh
docker exec -w /data/opentakserver/ca skitak-ots cp -p certs/opentakserver/renew.XXXXXX/previous.pem certs/opentakserver/opentakserver.pem
docker restart skitak-eud-handler
```

## Rebuild the iTAK-compatible image

For the QR deployment, explicitly select OTS 1.8.4 when building from the repository root.

```sh
docker build --build-arg OTS_VERSION=1.8.4 -f docker/opentakserver/Dockerfile -t skitak-ots:itak-1.8.4 .
```

The default build still uses 1.7.11. Configure the deployment to use the tested 1.8.4 image before recreating containers. A restart preserves a container patch, but replacing a container from an unpatched image loses it. Keep the previous image and back up the database and OTS data volume before rollout. Roll back to the previous compatible image if checks fail.

The build checks both upstream source hashes and runs isolated tests with a temporary CA. The enrolment decoder trims outer ASCII spaces on usernames. A certificate request must contain one common name matching that account exactly or with one extra leading ASCII space. The latter uses a restricted client name and the authenticated spelling for the certificate, device and files. Use distinct account names without surrounding spaces. Keep passwords, client certificates, keys and production data out of Git.

After rollout repeat the HTTPS checks above, then enrol a test phone and verify an authenticated connection on 8089. The automated tests use simulated account and database services.

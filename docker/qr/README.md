# QR enrolment for a running SkiTAK deployment

Use this optional add-on with OpenTAKServer 1.8.4, a working HTTPS dashboard, public DNS pointing directly at the Docker host, and the standard skitak-ots and skitak-nginx containers. The OTS network must resolve opentakserver. The dashboard must serve static files from its mounted dist directory. The certificate should be in /etc/letsencrypt/live/HOST with its matching archive directory. Verify streaming on TCP 8089. Allow inbound TCP 8446 in the provider firewall for enrolment. Docker port publishing can bypass UFW.

Run from the repository root on Ubuntu as root, substituting your hostname.

```sh
apt-get update && apt-get install -y qrencode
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

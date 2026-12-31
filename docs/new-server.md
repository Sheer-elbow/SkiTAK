# Set up SkiTAK on a new public server

These steps take a blank Ubuntu server to a working SkiTAK with a trusted
HTTPS certificate and iTAK sign-in by QR code. For how the pieces fit
together, see [deployment.md](deployment.md).

## What GitHub does not contain

The repository rebuilds the app, not your data. These stay on the server and
need their own private backup:

- `docker/.env` — passwords and secret keys
- the database — accounts, sessions and tracks
- the OTS data volume — the certificate authority that every enrolled phone trusts
- `/etc/letsencrypt` — replaceable, since a new certificate can be issued

A fresh install therefore starts empty, and phones must enrol again. To keep
existing accounts and phones, follow [Move an existing server](#move-an-existing-server).

## 1. Prepare the server

You need Ubuntu 24.04 with at least 2 GB of RAM, and a domain name whose DNS
record points straight at the server (not through a proxy such as Cloudflare's
orange cloud). Allow these inbound TCP ports in your provider's firewall:

| Port | Used for |
|---|---|
| 80 | certificate checks, redirect to HTTPS |
| 443 | dashboard and API |
| 8089 | live connection from phones |
| 8446 | phone sign-in by QR |

Docker's published ports can bypass `ufw`, so use the provider's firewall.

As root:

```sh
apt-get update
apt-get install -y docker.io docker-compose-v2 git make openssl curl certbot qrencode
```

On a server with 2 GB of RAM, add swap before building:

```sh
fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
echo '/swapfile none swap sw 0 0' >> /etc/fstab
```

## 2. Get the code and create the settings

Replace `tak.example.org` with your domain. Keep using the same terminal, or
set `HOST` again if you reconnect.

```sh
HOST=tak.example.org
git clone https://github.com/Sheer-elbow/SkiTAK /root/SkiTAK
cd /root/SkiTAK
make setup
sed -i "s/^SERVER_HOSTNAME=.*/SERVER_HOSTNAME=$HOST/" docker/.env
for name in POSTGRES_PASSWORD SECRET_KEY SECURITY_PASSWORD_SALT OTS_CA_PASSWORD SKITAK_ADMIN_PASSWORD MUMBLE_SUPERUSER_PASSWORD; do
    sed -i "s/^$name=.*/$name=$(openssl rand -hex 24)/" docker/.env
done
chmod 600 docker/.env
```

Run that loop once only. Changing these values after the first start locks you
out of the existing database and accounts. For Ordnance Survey maps, also set
`OS_MAPS_API_KEY` in `docker/.env`.

## 3. Build and start

```sh
docker run --rm -v "$PWD/dashboard:/app" -w /app node:22 sh -c 'npm ci && npm run build'
make build
make up
make smoke
```

The first start takes a minute or two. The site uses a self-signed certificate
until the next step.

## 4. Switch to a trusted certificate

```sh
certbot certonly --webroot -w /var/www/skitak-acme -d "$HOST"
printf '#!/bin/sh\ndocker exec skitak-nginx nginx -s reload\n' > /etc/letsencrypt/renewal-hooks/deploy/skitak-nginx
chmod 755 /etc/letsencrypt/renewal-hooks/deploy/skitak-nginx
make public
docker exec skitak-ots curl -fsS http://localhost:8081/api/skitak/health
bash docker/nginx/check.sh "https://$HOST"
```

The hook makes Nginx load each renewed certificate. From now on start the
stack with `make public`, because `make up` goes back to the self-signed one.

Check that renewal works with `certbot renew --dry-run`.

## 5. Turn on phone sign-in

```sh
bash docker/qr/streaming-cert.sh "$HOST"
bash docker/qr/enable.sh "$HOST"
```

Rerun `enable.sh` whenever you rebuild the dashboard, because the build clears
the QR image. Rerun `streaming-cert.sh` monthly: it renews the phone
connection's certificate when it is within 30 days of expiry.
[docker/qr/README.md](../docker/qr/README.md) covers both in detail.

## 6. Connect a phone

1. Sign in to `https://your-domain/` as `administrator`. The password is in
   `docker/.env` (`grep ADMIN docker/.env`).
2. On the Clients page, add the skier with a callsign that has no spaces, open
   them and press **Create skier account & QR**.
3. Open `https://your-domain/phone.html`, choose the skier, and send them the
   private link. It gives them their username and a one-use code.
4. In iTAK: Settings → Network → Servers → + → Scan QR, and scan
   `https://your-domain/itak.png` from another screen. Enter the username, and
   the code as the password.

In the iPhone's settings, allow iTAK to use Location with Precise Location on.

## Move an existing server

On the old server, make a private backup:

```sh
cd /root/SkiTAK
install -d -m 700 /root/skitak-backup
cp docker/.env /root/skitak-backup/env
docker exec skitak-postgres sh -c 'pg_dump -U "$POSTGRES_USER" -Fc "$POSTGRES_DB"' > /root/skitak-backup/db.dump
docker run --rm --volumes-from skitak-ots:ro -v /root/skitak-backup:/backup --entrypoint tar skitak-ots:local czf /backup/ots-data.tgz -C /data opentakserver
```

Copy `/root/skitak-backup` to the new server over an encrypted connection, and
never put it in Git. On the new server do step 1, then clone the repository and
restore before the first full start, in place of the rest of step 2:

```sh
HOST=tak.example.org
git clone https://github.com/Sheer-elbow/SkiTAK /root/SkiTAK
cd /root/SkiTAK
install -m 600 /root/skitak-backup/env docker/.env
make build
C="docker compose -f docker/docker-compose.yml --env-file docker/.env"
$C up -d --wait postgres
docker exec -i skitak-postgres sh -c 'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists' < /root/skitak-backup/db.dump
$C run --rm --no-deps -T --entrypoint tar -v /root/skitak-backup:/backup:ro opentakserver xzf /backup/ots-data.tgz -C /data
```

Point DNS at the new server, then continue from step 3. Phones that were
already enrolled reconnect without signing in again if the domain is the same.

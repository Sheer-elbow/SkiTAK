#!/usr/bin/env python3
"""Stand-in for the SkiTAK server's CoT port, for the app's connection tests.

    python3 test-server.py <folder>

Issues certificates with the same openssl settings as OpenTAKServer 1.8.4
(certificate_authority.py) and docker/qr/streaming-cert.sh, writes the reply
/api/skitak/enroll/<token> would give to <folder>/payload.json, then listens on:

    18089  normal
    18090  drops its first connection, then normal
    18091  certificate from a CA the phone doesn't know
    18443  the invite page's enrolment reply, over HTTPS, for any token

Each event received is acknowledged with one naming who sent what.
"""
import base64
import http.server
import json
import socketserver
import ssl
import subprocess
import sys
import threading
from pathlib import Path
from xml.etree import ElementTree
from xml.sax.saxutils import quoteattr

PASSWORD = "atakatak"
CALLSIGN = "KeenLynx3"


def openssl(*args):
    return subprocess.run(
        ["openssl", *map(str, args)], check=True, capture_output=True, text=True
    ).stdout


def create_ca(folder):
    folder.mkdir(parents=True)
    config = folder / "ca.cfg"
    config.write_text(
        "[req]\ndistinguished_name=dn\n[dn]\n"
        "[v3_ca]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,cRLSign,keyCertSign\n"
        "[client]\nbasicConstraints=critical,CA:FALSE\n"
        "keyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=critical,clientAuth\n"
        "[server]\nbasicConstraints=critical,CA:FALSE\n"
        "keyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n"
        "subjectAltName=DNS:localhost\n"
    )
    openssl("req", "-new", "-sha256", "-x509", "-days", 3650, "-extensions", "v3_ca",
            "-newkey", "rsa:2048", "-nodes", "-keyout", folder / "ca.key", "-out", folder / "ca.pem",
            "-config", config, "-subj", f"/C=GB/O=SkiTAK/CN={folder.name}")


def issue(ca, name, kind, days):
    key, csr, pem = (ca / f"{name}{ext}" for ext in (".key", ".csr", ".pem"))
    openssl("req", "-new", "-newkey", "rsa:2048", "-sha256", "-nodes", "-keyout", key,
            "-out", csr, "-subj", f"/C=GB/O=SkiTAK/CN={name}", "-config", ca / "ca.cfg")
    openssl("x509", "-sha256", "-req", "-days", days, "-in", csr, "-CA", ca / "ca.pem",
            "-CAkey", ca / "ca.key", "-out", pem, "-set_serial", 10000 + len(name),
            "-extensions", kind, "-extfile", ca / "ca.cfg")
    pem.write_text(pem.read_text() + (ca / "ca.pem").read_text())
    return pem, key


class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            self.request.do_handshake()
        except OSError as error:  # expected when the phone refuses port 18091
            print(f"<!-- handshake failed: {error} -->", flush=True)
            return
        if self.server.drops > 0:
            self.server.drops -= 1
            return
        subject = dict(pair[0] for pair in self.request.getpeercert()["subject"])
        received = b""
        while data := self.request.recv(65536):
            received += data
            while (end := received.find(b"</event>")) >= 0:
                end += len(b"</event>")
                event = ElementTree.fromstring(received[:end])
                received = received[end:]
                print(ElementTree.tostring(event, encoding="unicode"), flush=True)
                self.request.sendall(
                    f'<event uid="ack" type={quoteattr(event.get("type"))}'
                    f' cn={quoteattr(subject["commonName"])}></event>'.encode()
                )


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, port, ca, trusted_ca, drops=0):
        super().__init__(("localhost", port), Handler)
        self.drops = drops
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(*issue(ca, "localhost", "server", 365))
        context.load_verify_locations(trusted_ca / "ca.pem")
        context.verify_mode = ssl.CERT_REQUIRED
        self.socket = context.wrap_socket(self.socket, server_side=True, do_handshake_on_connect=False)


class Enrolment(http.server.BaseHTTPRequestHandler):
    payload = b""

    def do_GET(self):
        found = self.path.startswith("/api/skitak/enroll/")
        body = self.payload if found else b""
        self.send_response(200 if found else 404)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def enrolment_server(ca, payload):
    Enrolment.payload = payload
    server = http.server.ThreadingHTTPServer(("localhost", 18443), Enrolment)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(ca / "localhost.pem", ca / "localhost.key")
    server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
    return server


def main():
    folder = Path(sys.argv[1])
    ca, stranger = folder / "ca", folder / "stranger"
    create_ca(ca)
    create_ca(stranger)

    pem, key = issue(ca, CALLSIGN, "client", 3650)
    p12 = folder / "client.p12"
    # macOS's own LibreSSL has no -legacy: the older format is all it writes
    legacy = [] if openssl("version").startswith("LibreSSL") else ["-legacy"]
    openssl("pkcs12", *legacy, "-export", "-in", pem, "-inkey", key, "-out", p12,
            "-name", CALLSIGN, "-passout", f"pass:{PASSWORD}")

    servers = [Server(18089, ca, ca), Server(18090, ca, ca, drops=1), Server(18091, stranger, ca)]
    payload = json.dumps({
        "callsign": CALLSIGN,
        "teamName": "Family",
        "teamColor": "Orange",
        "sessionId": None,
        "serverAddress": "localhost",
        "serverPort": 18089,
        "caCertBase64": base64.b64encode((ca / "ca.pem").read_bytes()).decode(),
        "clientP12Base64": base64.b64encode(p12.read_bytes()).decode(),
        "p12Passphrase": PASSWORD,
    })
    servers.append(enrolment_server(ca, payload.encode()))
    (folder / "payload.json").write_text(payload)

    for server in servers[1:]:
        threading.Thread(target=server.serve_forever, daemon=True).start()
    servers[0].serve_forever()


if __name__ == "__main__":
    main()

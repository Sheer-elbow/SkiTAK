#!/usr/bin/env python3
"""Stand-in for the SkiTAK server's CoT port, for the app's connection tests.

    python3 test-server.py <folder>

Issues certificates with the same openssl settings as OpenTAKServer 1.8.4
(certificate_authority.py) and docker/qr/streaming-cert.sh, writes the reply
/api/skitak/enroll/<token> would give to <folder>/payload.json, then listens on:

    18089  normal
    18090  drops its first connection, then normal
    18091  certificate from a CA the phone doesn't know
    18093  another member's certificate, posing as the server
    18092  normal, with two other people in the group, who have sent a message
           and shared a point. One of them sends an SOS once the phone has
           cancelled its own, until the phone clears it. One shares a route
    18094  loses the first SOS without a word, then normal
    18443  the invite page's enrolment reply, over HTTPS, for any token

Each event received is acknowledged with one naming who sent what. Asked to
catch up, it also says whether it has an SOS from the phone.
"""
import base64
import http.server
import json
import socketserver
import ssl
import subprocess
import sys
import threading
import time
from pathlib import Path
from xml.etree import ElementTree
from xml.sax.saxutils import quoteattr

PASSWORD = "atakatak"
CALLSIGN = "KeenLynx3"
ICON = Path(__file__).resolve().parents[1] / "server/skitak/icons/a-h.png"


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


def own_sos(uid):
    """How server/skitak/sos.py lists an SOS that the phone itself sent."""
    return f'<sos uid={quoteattr(uid)} clear="1"/>'


class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            self.request.do_handshake()
        except OSError as error:  # expected when the phone refuses 18091 and 18093
            print(f"<!-- handshake failed: {error} -->", flush=True)
            return
        if self.server.drops > 0:
            self.server.drops -= 1
            return
        subject = dict(pair[0] for pair in self.request.getpeercert()["subject"])
        received, sos = b"", ""
        while data := self.request.recv(65536):
            received += data
            while (end := received.find(b"</event>")) >= 0:
                end += len(b"</event>")
                event = ElementTree.fromstring(received[:end])
                received = received[end:]
                print(ElementTree.tostring(event, encoding="unicode"), flush=True)
                if event.get("type") == "b-a-o-tbl":
                    if self.server.loses > 0:
                        self.server.loses -= 1
                        continue
                    sos = own_sos(event.get("uid").removesuffix("-9-1-1"))
                elif event.get("type") == "b-a-o-can":
                    sos = ""
                open_sos = f"<__sos>{sos}</__sos>" if event.get("type") == "t-x-skitak" else ""
                self.request.sendall(
                    f'<event uid="ack" type={quoteattr(event.get("type"))}'
                    f' cn={quoteattr(subject["commonName"])}>{open_sos}</event>'.encode()
                )


def group_event(uid, name, kind, lat, lon, detail, endpoint=' endpoint="*:-1:stcp"'):
    def stamp(seconds):
        return time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(time.time() + seconds))
    return (
        f'<event how="m-g" stale="{stamp(300)}" start="{stamp(0)}" time="{stamp(0)}"'
        f' type="{kind}" uid="{uid}" version="2.0">'
        f'<point ce="5.0" hae="2450.0" lat="{lat:.6f}" le="8.0" lon="{lon:.6f}"/>'
        f'<detail><contact callsign="{name}"{endpoint}/>{detail}</detail></event>'
    ).encode()


def catch_up(sos_open, own=""):
    """What server/skitak/sharing.py answers to t-x-skitak."""
    dest = '<marti><dest group="skitak-1"/></marti>'
    sos = '<sos uid="TEST-2" clear="1"/>' if sos_open else ""
    sos += own
    yield group_event("skitak-teams", "", "t-x-skitak", 0, 0, (
        '<team id="skitak-1" name="Family" color="Orange"/>'
        '<team id="skitak-2" name="Fast group" color="Cyan"/><item uid="TEST-LUNCH"/>'
        '<choice path="1/Google/dining.png" name="Food"/>'
        f"<__sos>{sos}</__sos>"), "")
    yield group_event("GeoChat.TEST-1.All Chat Rooms.1", "", "b-t-f", 0, 0, (
        '<__chat id="All Chat Rooms" chatroom="All Chat Rooms" senderCallsign="SwiftHare22">'
        '<chatgrp uid0="TEST-1" uid1="All Chat Rooms" id="All Chat Rooms"/></__chat>'
        f"<remarks>Lunch at one?</remarks>{dest}"), "")
    yield group_event("TEST-LUNCH", "Lunch", "b-m-p-s-m", 45.4562, 6.9022, (
        f'<link uid="TEST-1" parent_callsign="SwiftHare22" relation="p-p"/>{dest}'), "")


ROUTE = ElementTree.fromstring(
    f'<route id="0a000000-0000-4000-8000-000000000001" v="{time.time_ns() // 10**6}" name="Morning loop" by="SwiftHare22" to="Family"'
    ' own="0" public="0" line="45.4590,6.8975,2100 45.4575,6.9000,2150 45.4580,6.9040,2200"/>')


def change_route(event, routes):
    """What server/skitak/routes.py does with a route that the phone saves or deletes."""
    for saved in event.iter("save"):
        route = ElementTree.Element("route", {
            **saved.attrib, "v": str(time.time_ns() // 10**6), "by": CALLSIGN, "own": "1",
            "to": "Family" if saved.find("team") is not None else ""})
        route.extend(saved)
        routes[saved.get("id")] = route
    for deleted in event.iter("delete"):
        routes.pop(deleted.get("id"), None)
    return ["<changed/>"]


def route_answer(routes):
    yield from (ElementTree.tostring(route, encoding="unicode") for route in routes.values())
    has = "".join(f'<has id="{key}" v="{route.get("v")}"/>' for key, route in routes.items())
    yield ('<routes><team id="skitak-1" name="Family" color="Orange"/>'
           f'<person id="7" name="SwiftHare22"/>{has}</routes>')


class GroupHandler(socketserver.BaseRequestHandler):
    """Events in the form OpenTAKServer 1.8.4 passes them on."""

    def handle(self):
        self.request.do_handshake()
        self.request.settimeout(1)
        received, step, sos_open, own = b"", 0, False, ""
        routes = {ROUTE.get("id"): ROUTE}
        while True:
            try:
                data = self.request.recv(65536)
                if not data:
                    return
                received += data
            except TimeoutError:
                pass
            while (end := received.find(b"</event>")) >= 0:
                end += len(b"</event>")
                event, received = received[:end], received[end:]
                print(event.decode(), flush=True)
                if b"<icon " in event:  # the picture of one marker is enough here
                    png = base64.b64encode(ICON.read_bytes()).decode()
                    self.request.sendall(group_event("skitak-pictures", "", "t-x-skitak", 0, 0, (
                        f'<icon path="1/Google/dining.png" png="{png}"/>'), ""))
                elif b'type="t-x-skitak"' in event:
                    self.request.sendall(b"".join(catch_up(sos_open, own)))
                if b'type="t-x-skitak-routes"' in event:
                    xml = ElementTree.fromstring(event[event.index(b"<event"):])
                    for detail in route_answer(routes) if b"<ask/>" in event else change_route(xml, routes):
                        self.request.sendall(group_event("routes", "", "t-x-skitak-routes", 0, 0, detail, ""))
                if b"<__skitak/>" in event:  # the sender's own copy, to confirm it
                    self.request.sendall(event[event.index(b"<event"):])
                if b'type="b-a-o-tbl"' in event:
                    uid = ElementTree.fromstring(event[event.index(b"<event"):]).get("uid")
                    own = own_sos(uid.removesuffix("-9-1-1"))
                if b'type="b-a-o-can"' in event:
                    sos_open, own = True, ""
                    self.request.sendall(group_event(
                        "TEST-2-9-1-1", "BoldFox7", "b-a-o-tbl", 45.4592, 6.9010,
                        '<emergency type="911">BoldFox7</emergency>'))
                if b'type="t-x-skitak-clear-sos"' in event:  # server/skitak/sos.py
                    sos_open = False
                    self.request.sendall(group_event(
                        "TEST-2-9-1-1", "BoldFox7", "b-a-o-can", 45.4592, 6.9010,
                        '<emergency cancel="true">BoldFox7</emergency>'))
            step += 1
            for uid, name, colour, lat, lon in (
                ("TEST-1", "SwiftHare22", "Orange", 45.4530 + step * 0.00005, 6.9075),
                ("TEST-2", "BoldFox7", "Cyan", 45.4592, 6.9010),
            ):
                self.request.sendall(group_event(uid, name, "a-f-G-U-C", lat, lon, (
                    f'<__group name="{colour}" role="Team Member"/>'
                    '<track course="10.0" speed="5.5"/><status battery="76"/>')))


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, port, ca, trusted_ca, drops=0, loses=0, handler=Handler, certificate=None):
        super().__init__(("localhost", port), handler)
        self.drops, self.loses = drops, loses
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(*(certificate or issue(ca, "localhost", "server", 365)))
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

    servers = [Server(18089, ca, ca), Server(18090, ca, ca, drops=1), Server(18091, stranger, ca),
               Server(18094, ca, ca, loses=1),
               Server(18093, ca, ca, certificate=issue(ca, "Member", "client", 365)),
               Server(18092, ca, ca, handler=GroupHandler)]
    payload = {
        "callsign": CALLSIGN,
        "teamName": "Family",
        "teamColor": "Orange",
        "serverAddress": "localhost",
        "serverPort": 18089,
        "caCertBase64": base64.b64encode((ca / "ca.pem").read_bytes()).decode(),
        "clientP12Base64": base64.b64encode(p12.read_bytes()).decode(),
        "p12Passphrase": PASSWORD,
    }
    servers.append(enrolment_server(ca, json.dumps(payload | {"serverPort": 18092}).encode()))
    (folder / "payload.json").write_text(json.dumps(payload))

    for server in servers[1:]:
        threading.Thread(target=server.serve_forever, daemon=True).start()
    servers[0].serve_forever()


if __name__ == "__main__":
    main()

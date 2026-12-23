"""Generate an ATAK QR locally on a trusted computer with Python 3 and qrencode."""
import argparse
import getpass
import http.client
import json
import re
import subprocess
import sys
import time
from http.cookies import SimpleCookie
from urllib.parse import parse_qs, urlsplit

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("host")
parser.add_argument("username", help="The skier's existing OpenTAKServer username")
args = parser.parse_args()
if not re.fullmatch(r"[a-z0-9][a-z0-9.-]*[.][a-z]+", args.host):
    parser.error("Use a DNS name without scheme or port")
if not sys.stdin.isatty() or not sys.stdout.isatty():
    parser.error("Use a private interactive terminal")
if not re.fullmatch(r"[A-Za-z0-9_.@+-]+", args.username):
    parser.error("Unsupported username")
cookies = SimpleCookie()
headers = {"Content-Type": "application/json", "Accept": "application/json"}


def post(path, data):
    # Never redirect a login or token request to another host.
    conn = http.client.HTTPSConnection(args.host, timeout=15)
    try:
        conn.request("POST", path, json.dumps(data), headers)
        response = conn.getresponse()
        if response.status != 200:
            sys.exit(f"{path} returned HTTP {response.status}")
        for name, value in response.getheaders():
            if name.lower() == "set-cookie":
                cookies.load(value)
        headers["Cookie"] = "; ".join(m.OutputString(attrs=[]) for m in cookies.values())
        return json.loads(response.read())
    finally:
        conn.close()


print(f"Creating a personal code for {args.username} on {args.host}. This may replace a previous code.")
login = post("/api/login?include_auth_token", {
    "username": args.username, "password": getpass.getpass("Skier password: ")
}).get("response", {})
if login.get("errors") or not (login.get("authentication_token") or cookies):
    sys.exit("Login failed or another authentication step is required")
if login.get("csrf_token"):
    headers["X-CSRF-Token"] = login["csrf_token"]
if login.get("authentication_token"):
    headers["Authentication-Token"] = login["authentication_token"]
now = int(time.time())
result = post("/api/atak_qr_string", {
    "username": args.username, "max": 1, "nbf": now - 30, "exp": now + 600
})
qr = result.get("qr_string", "")
url = urlsplit(qr)
query = parse_qs(url.query)
if (not result.get("success") or url.scheme != "tak" or url.netloc != "com.atakmap.app"
        or url.path != "/enroll" or query.get("host") not in ([args.host], [args.host + ":8089"])
        or query.get("username") != [args.username] or not query.get("token")):
    sys.exit("Unexpected enrolment response. No QR displayed.")
print("Scan privately with ATAK within 10 minutes. Close this terminal afterwards.")
subprocess.run(["qrencode", "-t", "ANSIUTF8"], input=qr.encode(), check=True)

"""Run with python test_itak.py /path/to/patched/opentakserver.

Only run against trusted source. Exercise the OTS functions without importing
the production app or connecting to a database. All keys are temporary.
"""
import ast
import base64
import datetime
import logging
import os
import random
import re
import subprocess
import sys
import tempfile
import traceback
import unittest
from pathlib import Path
from types import SimpleNamespace as NS
from unittest.mock import MagicMock, Mock
from urllib.parse import urlparse

import bleach
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID


def load_functions(path, names, namespace):
    tree = ast.parse(path.read_text())
    for name in names:
        fn, = [n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == name]
        fn.decorator_list = []
        exec(compile(ast.Module([fn], []), str(path), "exec"), namespace)


class Enrollment(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                     "-subj", "/CN=TestOnly", "-out", "ca.pem", "-keyout", "ca-do-not-share.key")
        (self.folder / "ca_config.cfg").write_text(
            "[client]\nbasicConstraints=CA:FALSE\nextendedKeyUsage=clientAuth\n")
        self.key = ec.generate_private_key(ec.SECP256R1())
        app = NS(config=dict(OTS_CA_FOLDER=tmp.name, OTS_CA_EXPIRATION_TIME=1,
                             OTS_CA_PASSWORD="test", OTS_MARTI_HTTPS_PORT=8443),
                 security=MagicMock())
        user = NS(id=42, username="Skier", password="mock-hash")
        app.security.datastore.find_user.side_effect = lambda username: user if username == "Skier" else None
        self.db = MagicMock()
        logger = logging.getLogger("test")
        self.env = dict(globals(), app=app, db=self.db, logger=logger,
                        verify_password=lambda p, h: p == "test:only" and h == user.password,
                        Token=NS(verify_token=lambda *_: False), EUD=lambda: NS(callsign="test"),
                        Certificate=NS, gettext=str, jsonify=lambda value: value,
                        sqlalchemy=NS(exc=NS(IntegrityError=RuntimeError)))
        load_functions(root / "certificate_authority.py", ["sign_csr"], self.env)
        load_functions(root / "blueprints/marti_api/certificate_enrollment_api.py",
                       ["decode_authorization_header", "basic_auth", "sign_csr_v2"], self.env)
        ca = NS(app=app, logger=logger)
        self.sign = Mock(wraps=lambda *a, **kw: self.env["sign_csr"](ca, *a, **kw))
        self.env["CertificateAuthority"] = lambda *_: NS(sign_csr=self.sign)

    def openssl(self, *args):
        subprocess.run(["openssl", *args], cwd=self.folder, check=True, capture_output=True)

    def enroll(self, *names, username="Skier", password="test:only", corrupt=False):
        subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, n) for n in names])
        csr = x509.CertificateSigningRequestBuilder().subject_name(subject).sign(self.key, hashes.SHA256())
        raw = csr.public_bytes(serialization.Encoding.DER)
        if corrupt:
            raw = raw[:-1] + bytes([raw[-1] ^ 1])
        auth = base64.b64encode(f"{username}:{password}".encode()).decode()
        self.env["request"] = NS(headers={"Authorization": "Basic " + auth, "Accept": "text/plain"},
                                 args={"clientUID": "test-device"}, data=base64.encodebytes(raw),
                                 url_root="https://example.org:8446/")
        return self.env["sign_csr_v2"]()

    def test_device_and_response(self):
        for name in ("Skier", " Skier"):
            with self.subTest(name=name):
                self.db.reset_mock()
                result = self.enroll(name, username=name)
                self.assertEqual(result[1], 200, result)
                self.assertEqual(result[2]["Content-Type"], "text/plain")
                device, record = [call.args[0] for call in self.db.session.add.call_args_list]
                self.assertEqual((device.user_id, record.eud_uid), (42, "test-device"))
                self.assertEqual(record.common_name, "Skier")
                path = self.folder / "certs/Skier/Skier.pem"
                self.assertEqual(Path(record.user_cert_filename), path)
                cert = x509.load_der_x509_certificate(base64.b64decode(result[0]["signedCert"]))
                self.assertEqual(cert, x509.load_pem_x509_certificate(path.read_bytes()))
                self.assertEqual(cert.subject, x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Skier")]))
                self.assertEqual(cert.public_key().public_numbers(), self.key.public_key().public_numbers())
                self.openssl("verify", "-purpose", "sslclient", "-CAfile", "ca.pem", str(path))

    def test_rejection_before_signing(self):
        self.assertEqual(self.enroll(" Skier", username=" Skier", password="wrong")[1], 401)
        self.assertEqual(self.enroll("Skier", corrupt=True)[1], 400)
        for names in [("Other",), ("  Skier",), ("Skier ",), ("Skier", "Other"), ()]:
            with self.subTest(names=names):
                self.assertEqual(self.enroll(*names)[1], 400)
        self.sign.assert_not_called()
        self.db.session.add.assert_not_called()

    def test_server_renewal(self):
        host = "server.example.org"
        self.env["server_config"] = NS(render=lambda **kw: (
            "[server]\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\n"
            f"subjectAltName=DNS:{kw['common_name']}\n"))
        subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, host)])
        csr = x509.CertificateSigningRequestBuilder().subject_name(subject).sign(self.key, hashes.SHA256())
        self.sign(csr.public_bytes(serialization.Encoding.PEM), host, server=True)
        path = self.folder / "certs" / host / (host + ".pem")
        self.openssl("verify", "-purpose", "sslserver", "-verify_hostname", host,
                     "-CAfile", "ca.pem", str(path))


if __name__ == "__main__":
    root = Path(sys.argv.pop(1)).resolve()
    unittest.main()

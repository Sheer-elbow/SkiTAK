"""Apply the SkiTAK iTAK compatibility changes to stock OpenTAKServer 1.8.4."""
from hashlib import sha256
from pathlib import Path
import sys

API = "blueprints/marti_api/certificate_enrollment_api.py"
CA = "certificate_authority.py"
STOCK = {
    API: "421cd44c5e26aa6f3e508d14401e4248161bbcaaa18e760b26c9c1a39c77d8ce",
    CA: "e3ee833934361ec92806ba31daae28ccf2151fadca346193db0155af96acb01c",
}


def enrolment(s):
    s = s.replace("bleach.clean(username)", 'bleach.clean(username.strip(" "))', 1)
    s = s.replace("common_name = x509_cert.subject.get_attributes_for_oid(NameOID.COMMON_NAME)[0].value",
                  '''names = x509_cert.subject.get_attributes_for_oid(NameOID.COMMON_NAME)
        if len(names) != 1 or not x509_cert.is_signature_valid:
            return "Invalid certificate request", 400
        common_name = names[0].value''')
    s = s.replace("if common_name != username:", '''# iTAK can prefix the authenticated name with one ASCII space.
        padded = common_name == " " + username
        if common_name != username and not padded:''')
    i = s.index("        logger.debug(", s.index("        padded ="))
    j = s.index("        username, password =", i)
    k = s.index("        user = app.security", j)
    s = s[:i] + "        common_name = username\n" + s[i:j] + s[k:]
    return s.replace("sign_csr(csr.encode(), common_name, False)",
                     "sign_csr(csr.encode(), username, False, canonical_cn=padded)")


def signer(s):
    start = s.index("    def sign_csr(")
    body = s[start:].replace("common_name, server=False):", '''common_name, server=False, *, canonical_cn=False):
        if canonical_cn:
            if server or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,63}", common_name):
                raise ValueError("Invalid client name")''', 1)
    return s[:start] + body.replace("self.logger.debug(command)", '''if canonical_cn:
            command += " -subj /CN=" + common_name
        self.logger.debug("Signing certificate request")''', 1)


def apply(root):
    changes = {}
    for name, transform in [(API, enrolment), (CA, signer)]:
        path = root / name
        source = path.read_bytes()
        if sha256(source).hexdigest() != STOCK[name]:
            raise SystemExit(f"Expected unmodified OTS 1.8.4 file: {name}")
        result = transform(source.decode()).encode()
        compile(result, name, "exec")
        print(name, sha256(result).hexdigest())
        changes[path] = result
    for path, result in changes.items():
        path.write_bytes(result)


if __name__ == "__main__":
    apply(Path(sys.argv[1]))

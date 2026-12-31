"""Make stock OpenTAKServer 1.8.4 check teams before delivering direct messages."""
import sys
from hashlib import sha256
from pathlib import Path

NAME = "cot_parser/cot_parser.py"
STOCK = "b431b93f2df2152090bb3773f0db151e46f53bdb7fa0dc4f4fa4b3d83f13d3b0"

IMPORT = "class CoTController:\n"
LOOP = """            for destination in destinations:
                # ATAK and WinTAK use callsign, iTAK uses uid
"""


def patch(source):
    for anchor in (IMPORT, LOOP):
        if source.count(anchor) != 1:
            raise SystemExit(f"Expected exactly one: {anchor!r}")
    source = source.replace(
        IMPORT, "from skitak.direct_messages import may_message  # noqa: E402\n\n\n" + IMPORT
    )
    return source.replace(LOOP, """            for destination in destinations:
                # SkiTAK: people can only message those who can see them
                with self.context:
                    allowed = may_message(db.session, user_id, destination.attrs)
                if not allowed:
                    continue

                # ATAK and WinTAK use callsign, iTAK uses uid
""")


if __name__ == "__main__":
    path = Path(sys.argv[1]) / NAME
    stock = path.read_bytes()
    if sha256(stock).hexdigest() != STOCK:
        raise SystemExit(f"Expected unmodified OTS 1.8.4 file: {NAME}")
    result = patch(stock.decode())
    compile(result, NAME, "exec")
    path.write_bytes(result.encode())

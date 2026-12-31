"""Make stock OpenTAKServer 1.8.4 keep each phone's messages private to it.

See server/skitak/direct_messages.py for why.
"""
import re
import sys
from hashlib import sha256
from pathlib import Path


def swap(source, old, new):
    if source.count(old) != 1:
        raise SystemExit(f"Expected exactly one: {old!r}")
    return source.replace(old, new)


def patch_parser(source):
    """Deliver direct messages only to phones the sender may reach."""
    source = swap(source, "class CoTController:\n", """from types import SimpleNamespace  # noqa: E402

from skitak.direct_messages import queues_to_message  # noqa: E402


class CoTController:
""")
    return swap(source, """            for destination in destinations:
                # ATAK and WinTAK use callsign, iTAK uses uid
""", """            with self.context:
                queues = queues_to_message(db.session, user_id, [d.attrs for d in destinations])
            for queue in queues:
                destination = SimpleNamespace(attrs={"callsign": queue})
                # ATAK and WinTAK use callsign, iTAK uses uid
""")


def patch_handler(source):
    """Name a phone's queue after its account, not what the phone calls itself."""
    source = swap(source, "class EudHandler", """from skitak.direct_messages import phone_queue  # noqa: E402


class EudHandler""")
    source = swap(source, "            self.uid = uid\n", """            self.uid = uid
            self.phone_queue = phone_queue(self.user.id if self.user else None, uid)
""")
    # There is now one queue where there were two, so listen to it once
    source = swap(source, """                        self.rabbit_channel.basic_consume(
                            queue=self.callsign, on_message_callback=self.on_message, auto_ack=True
                        )
""", "")
    source, count = re.subn(
        r"""((?:queue|routing_key)(?:=|": ))self\.(?:uid|callsign)\b""",
        r"\1self.phone_queue", source,
    )
    if count != 28:
        raise SystemExit(f"Expected 28 uses of a phone's queue, found {count}")
    return source


FILES = {
    "cot_parser/cot_parser.py": (
        "b431b93f2df2152090bb3773f0db151e46f53bdb7fa0dc4f4fa4b3d83f13d3b0", patch_parser),
    "eud_handler/EudHandler.py": (
        "27d1bfa115a6c538c016ee06d0237b59223c04fb31c2eb13482a467eb870d23f", patch_handler),
}

if __name__ == "__main__":
    for name, (stock_hash, patch) in FILES.items():
        path = Path(sys.argv[1]) / name
        stock = path.read_bytes()
        if sha256(stock).hexdigest() != stock_hash:
            raise SystemExit(f"Expected unmodified OTS 1.8.4 file: {name}")
        result = patch(stock.decode())
        compile(result, name, "exec")
        path.write_bytes(result.encode())

"""Make stock OpenTAKServer 1.8.4 keep each phone's messages private to it, and
pass on team chat and shared points as SkiTAK decides, and tell a phone that
reconnects about an SOS it missed, and not lose what a connected phone sends.

See server/skitak/direct_messages.py, sharing.py, sos.py and phone_connection.py for why.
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
    """Let SkiTAK decide who gets chat, points and direct messages."""
    source = swap(source, "class CoTController:\n", """from skitak.sharing import route, send  # noqa: E402


class CoTController:
""")
    source = swap(source, """        destinations = event.find_all("dest")
        if destinations:
""", """        with self.context:
            deliveries = route(db.session, user_id, uid, event)
        if deliveries is not None:
            send(self.rabbit_channel, deliveries, self.context.app.config.get("OTS_RABBITMQ_TTL"))
            return

        destinations = event.find_all("dest")
        if destinations:
""")
    # OTS fails on a longer message, and nobody would get it
    source = swap(source, "geochat.remarks = remarks.text\n", "geochat.remarks = remarks.text[:255]\n")
    # Removing a marker isn't the phone disconnecting
    return swap(source, """if event.attrs["type"] == "t-x-d-d":""",
                """if event.attrs["type"] == "t-x-d-d" and not event.find("__forcedelete"):""")


def patch_connection(source):
    """Only use RabbitMQ from pika's thread, and disconnect a phone that can't be heard."""
    for call in """self.handle_cot(c + "</event>")""", """self.handle_auth(c + "</auth>")""":
        source = swap(source, call, f"in_pika_thread(self.rabbit_connection.ioloop, {call.replace('(', ', ', 1)}")
    source = swap(source, """            cot = ""

        self.close_connection()
""", """            cot = ""

        if self.iothread.is_alive():
            self.rabbit_connection.ioloop.add_callback_threadsafe(self.close_connection)
            self.iothread.join(10)  # it ends once RabbitMQ has everything
        else:
            self.close_connection()
""")
    # A phone that is heard before the channel is open never gets a queue
    source = swap(source, """            self.rabbit_channel: Channel | None = None
""", """            self.rabbit_channel: Channel | None = None
            self.rabbit_ready = Event()
""")
    source = swap(source, """            self.logger.error("Failed to connect to rabbitmq: {}".format(e))
            return
""", """            self.logger.error("Failed to connect to rabbitmq: {}".format(e))
            raise
        if not self.rabbit_ready.wait(10):
            raise ConnectionError("No answer from RabbitMQ, disconnecting the phone")
""")
    source = swap(source, """        self.cached_messages.clear()
""", """        self.cached_messages.clear()
        self.rabbit_ready.set()
""")
    source = swap(source, """            self.cached_messages.append(event)
            self.logger.error("RabbitMQ channel is closed, not publishing cot")
            return
""", """            raise ConnectionError("RabbitMQ channel is closed, disconnecting the phone")
""")
    # Raising here would stop pika before RabbitMQ has everything
    source = swap(source, """            self.request.shutdown(SHUT_RDWR)
            self.request.close()
""", """            hang_up(self.request)
""")
    return swap(source, """        self.shutdown = True
        # self.request.shutdown(socket.SHUT_RDWR)
        # self.sock.close()
""", """        self.shutdown = True
        hang_up(self.request)  # so that the phone connects again now
""")


def patch_handler(source):
    """Name a phone's queue after its account, let one person have several phones, and
    tell a phone about SOSs it missed."""
    source = patch_connection(source)
    source = swap(source, "class EudHandler", """import time  # noqa: E402
from threading import Event  # noqa: E402

from skitak.direct_messages import phone_queue, record_name  # noqa: E402
from skitak.phone_connection import hang_up, in_pika_thread  # noqa: E402
from skitak.sos import tell_phone  # noqa: E402


class EudHandler""")
    source = swap(source, "            self.uid = uid\n", """            self.uid = uid
            self.phone_queue = phone_queue(self.user.id if self.user else None, uid)
""")
    # OTS refuses a second phone with the same name, and everything it then sends
    source = swap(source, """                if self.callsign:
                    eud.callsign = self.callsign
""", """                if self.callsign:
                    eud.callsign = record_name(db.session, self.user.id if self.user else None, uid, self.callsign)
""")
    # There is now one queue where there were two, so listen to it once
    source = swap(source, """                        self.rabbit_channel.basic_consume(
                            queue=self.callsign, on_message_callback=self.on_message, auto_ack=True
                        )
""", "")
    source = swap(source, """                            queue=self.uid, on_message_callback=self.on_message, auto_ack=True
                        )
""", """                            queue=self.uid, on_message_callback=self.on_message, auto_ack=True,
                            # Without signal, the phone's last connection can look alive for many
                            # minutes, and would otherwise take every other message
                            arguments={"x-priority": int(time.time())},
                        )
                        if self.user:
                            tell_phone(db.session, self.rabbit_channel, self.user.id, uid,
                                       self.app.config.get("OTS_RABBITMQ_TTL"))
""")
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

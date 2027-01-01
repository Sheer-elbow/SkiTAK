"""Run with python test_patch.py /path/to/patched/opentakserver.

Exercises the patched methods without the production app, database or RabbitMQ.
"""
import ast
import json
import re
import sys
import threading
import unittest
from contextlib import nullcontext
from pathlib import Path
from types import SimpleNamespace as NS
from unittest.mock import MagicMock, patch
from xml.etree.ElementTree import ParseError, fromstring

from bs4 import BeautifulSoup
from pika.adapters.select_connection import IOLoop
from skitak import phone_connection
from skitak.direct_messages import phone_queue
from skitak.sharing import Delivery, send

ROOT = Path(sys.argv.pop(1))


def load(name, function, env):
    tree = ast.parse((ROOT / name).read_text())
    assert any(
        isinstance(n, ast.ImportFrom) and (n.module or "").startswith("skitak.") for n in tree.body
    ), "not patched"
    fn, = [n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == function]
    exec(compile(ast.Module([fn], []), name, "exec"), env)
    return env[function]


class Routing(unittest.TestCase):
    def route(self, deliveries):
        parser = NS(context=nullcontext(), rabbit_channel=MagicMock())
        parser.context.app = NS(config={"OTS_NODE_ID": "server", "OTS_RABBITMQ_TTL": "1"})
        db = MagicMock()
        db.session.execute.return_value.all.return_value = [(NS(group=NS(name="skitak-blue")),)]
        decide = MagicMock(return_value=deliveries)
        run = load("cot_parser/cot_parser.py", "route_cot", dict(
            db=db, json=json, pika=MagicMock(), GroupUser=MagicMock(),
            route=decide, send=send, Group=NS(IN="IN", OUT="OUT"),
        ))
        event = BeautifulSoup("<event><dest callsign='7.UID'/></event>", "xml").event
        if deliveries is None:
            event.dest.decompose()
        run(parser, event, "SENDER-UID", 42)
        decide.assert_called_once_with(db.session, 42, "SENDER-UID", event)
        return [
            (c.kwargs["exchange"], c.kwargs["routing_key"])
            for c in parser.rabbit_channel.basic_publish.call_args_list
        ]

    def test_skitak_decides_who_gets_a_message(self):
        sent = self.route([Delivery("dms", ["7.FRIEND"], "<event/>", "SENDER-UID")])
        self.assertEqual(sent, [("dms", "7.FRIEND")])

    def test_a_refused_message_goes_nowhere(self):
        self.assertEqual(self.route([]), [])

    def test_positions_go_to_the_senders_groups(self):
        self.assertEqual(self.route(None), [("groups", "skitak-blue.OUT")])


class PhoneQueues(unittest.TestCase):
    def test_a_phone_only_touches_its_own_queue_whatever_it_calls_itself(self):
        env = {name: MagicMock() for name in (
            "db", "GroupUser", "Group", "Team", "EUD", "select", "pika", "json", "base64", "os",
            "datetime_from_iso8601_string", "uuid",
        )}
        env["db"].session.execute.return_value.all.return_value = [
            (NS(enabled=True, group=NS(name="skitak-blue")),)
        ]
        channel = MagicMock(is_closing=False, is_closed=False)
        phone = NS(user=NS(id=7), is_ssl=True, rabbit_channel=channel, logger=MagicMock(),
                   app=MagicMock(), bound_queues=[], group_memberships=[], phone_number=None,
                   on_message=None)
        # Claims someone else's ID, and the name of a queue the server uses itself
        event = BeautifulSoup('<event uid="ADMIN-UID" start="now"><detail>'
                              '<contact callsign="cot_parser"/></detail></event>', "xml").event
        handler = "eud_handler/EudHandler.py"
        tell = MagicMock()
        load(handler, "parse_device_info", {
            **env, "phone_queue": phone_queue, "tell_phone": tell, "time": NS(time=lambda: 1234.5),
            "record_name": lambda _db, _user_id, _uid, name: f"{name} (2)",
        })(phone, event)
        self.assertEqual(tell.call_args.args[2:4], (7, "ADMIN-UID"))  # about SOSs it missed
        load(handler, "unbind_rabbitmq_queues", {})(phone)

        queues = [c.kwargs["queue"] for c in channel.mock_calls if "queue" in c.kwargs]
        self.assertEqual(set(queues), {"7.ADMIN-UID"})
        direct = [c.kwargs["routing_key"] for c in channel.queue_bind.call_args_list
                  if c.kwargs["exchange"] == "dms"]
        self.assertEqual(set(direct), {"7.ADMIN-UID"})
        channel.basic_consume.assert_called_once()
        # The newest connection gets the messages, not one that died without signal
        self.assertEqual(channel.basic_consume.call_args.kwargs["arguments"], {"x-priority": 1234})
        self.assertEqual(phone.eud.callsign, "cot_parser (2)")  # recorded under a free name
        self.assertEqual(phone.callsign, "cot_parser")  # still shown under the name it chose


class Listening(unittest.TestCase):
    """OTS may only use RabbitMQ from the thread that runs pika's loop."""

    def setUp(self):
        self.loop, self.handled = IOLoop(), []
        self.thread = threading.Thread(target=self.loop.start, daemon=True)
        self.thread.start()

        def close():
            self.handled.append(("closed", threading.current_thread()))
            self.loop.stop()

        self.phone = NS(
            shutdown=False, logger=MagicMock(), iothread=self.thread, close_connection=close,
            rabbit_connection=NS(ioloop=self.loop), request=MagicMock(),
            handle_cot=lambda cot: self.handled.append((cot, threading.current_thread())),
        )
        self.phone.request.recv.side_effect = [b"<event>SOS</event>", b""]
        self.handle = load("eud_handler/EudHandler.py", "handle", dict(
            re=re, fromstring=fromstring, ParseError=ParseError,
            in_pika_thread=phone_connection.in_pika_thread,
        ))

    def test_an_sos_is_passed_on_in_pikas_thread(self):
        self.handle(self.phone)
        self.assertEqual(self.handled, [("<event>SOS</event>", self.thread), ("closed", self.thread)])

    def test_a_phone_is_dropped_if_pika_has_stalled(self):
        stalled = threading.Event()
        self.addCleanup(self.loop.add_callback_threadsafe, self.loop.stop)
        self.addCleanup(stalled.set)
        self.loop.add_callback_threadsafe(stalled.wait)
        # OTS runs each phone in a process of its own, which an error ends
        with patch.object(phone_connection, "TIMEOUT", 0.1), self.assertRaises(TimeoutError):
            self.handle(self.phone)

    def test_a_phone_is_dropped_when_rabbitmq_hangs_up(self):
        load("eud_handler/EudHandler.py", "on_channel_close",
             {"Channel": None, "hang_up": phone_connection.hang_up})(
            NS(logger=MagicMock(), callsign="A", rabbit_connection=None, request=self.phone.request), None, None)
        self.phone.request.shutdown.assert_called_once()

        publish = load("eud_handler/EudHandler.py", "publish_cot", {})
        with self.assertRaises(ConnectionError):  # rather than lose it quietly
            publish(NS(rabbit_channel=NS(is_open=False)), "<event/>")


if __name__ == "__main__":
    unittest.main()

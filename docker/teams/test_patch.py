"""Run with python test_patch.py /path/to/patched/opentakserver.

Exercises the patched methods without the production app, database or RabbitMQ.
"""
import ast
import json
import sys
import unittest
from contextlib import nullcontext
from pathlib import Path
from types import SimpleNamespace as NS
from unittest.mock import MagicMock

from bs4 import BeautifulSoup
from skitak.direct_messages import phone_queue

ROOT = Path(sys.argv.pop(1))


def load(name, function, env):
    tree = ast.parse((ROOT / name).read_text())
    assert any(
        isinstance(n, ast.ImportFrom) and n.module == "skitak.direct_messages" for n in tree.body
    ), "not patched"
    fn, = [n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == function]
    exec(compile(ast.Module([fn], []), name, "exec"), env)
    return env[function]


class DirectMessages(unittest.TestCase):
    def route(self, dests, groups=("skitak-blue",)):
        db = MagicMock()
        db.session.execute.return_value.all.return_value = [
            (NS(group=NS(name=name)),) for name in groups
        ]
        self.asked = []

        def queues_to_message(_, sender, dests):
            self.asked.append((sender, dests))
            return {"7.FRIEND"} if {"callsign": "Friend"} in dests else set()

        route = load("cot_parser/cot_parser.py", "route_cot", dict(
            db=db, json=json, pika=MagicMock(), GroupUser=MagicMock(), SimpleNamespace=NS,
            queues_to_message=queues_to_message, Group=NS(IN="IN", OUT="OUT"),
        ))
        context = nullcontext()
        context.app = NS(config={"OTS_NODE_ID": "server", "OTS_RABBITMQ_TTL": "1"})
        parser = NS(context=context, rabbit_channel=MagicMock())
        event = BeautifulSoup(f"<event><detail>{dests}</detail></event>", "xml").find("event")
        route(parser, event, "SENDER-UID", 42)
        return [
            (c.kwargs["exchange"], c.kwargs["routing_key"])
            for c in parser.rabbit_channel.basic_publish.call_args_list
        ]

    def test_only_allowed_phones_get_a_direct_message(self):
        sent = self.route('<dest callsign="Friend"/><dest uid="STRANGER"/>')
        self.assertEqual(sent, [("dms", "7.FRIEND")])
        self.assertEqual(self.asked, [(42, [{"callsign": "Friend"}, {"uid": "STRANGER"}])])

    def test_a_refused_message_does_not_go_to_a_group_instead(self):
        self.assertEqual(self.route('<dest callsign="Stranger"/>'), [])

    def test_anything_without_a_dest_goes_to_the_senders_groups(self):
        sent = self.route("", groups=("skitak-blue", "skitak-everyone"))
        self.assertEqual(sent, [("groups", "skitak-blue.OUT"), ("groups", "skitak-everyone.OUT")])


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
        load(handler, "parse_device_info", {**env, "phone_queue": phone_queue})(phone, event)
        load(handler, "unbind_rabbitmq_queues", {})(phone)

        queues = [c.kwargs["queue"] for c in channel.mock_calls if "queue" in c.kwargs]
        self.assertEqual(set(queues), {"7.ADMIN-UID"})
        direct = [c.kwargs["routing_key"] for c in channel.queue_bind.call_args_list
                  if c.kwargs["exchange"] == "dms"]
        self.assertEqual(set(direct), {"7.ADMIN-UID"})
        channel.basic_consume.assert_called_once()
        self.assertEqual(phone.callsign, "cot_parser")  # still shown under the name it chose


if __name__ == "__main__":
    unittest.main()

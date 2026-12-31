"""Run with python test_patch.py /path/to/patched/opentakserver.

Exercises the patched route_cot without the production app, database or RabbitMQ.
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
from skitak.direct_messages import may_message  # noqa: F401  the patched import must work

ROOT = Path(sys.argv.pop(1))


def load_route_cot(env):
    tree = ast.parse((ROOT / "cot_parser/cot_parser.py").read_text())
    assert any(
        isinstance(n, ast.ImportFrom) and n.module == "skitak.direct_messages" for n in tree.body
    ), "not patched"
    fn, = [n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == "route_cot"]
    exec(compile(ast.Module([fn], []), "cot_parser.py", "exec"), env)
    return env["route_cot"]


class DirectMessages(unittest.TestCase):
    def route(self, dests, groups=("skitak-blue",)):
        db = MagicMock()
        db.session.execute.return_value.all.return_value = [
            (NS(group=NS(name=name)),) for name in groups
        ]
        self.asked = []

        def may_message(_, sender, dest):
            self.asked.append((sender, dict(dest)))
            return "Friend" in dest.values() or "FRIEND-UID" in dest.values()

        route = load_route_cot(dict(
            db=db, json=json, pika=MagicMock(), GroupUser=MagicMock(), may_message=may_message,
            Group=NS(IN="IN", OUT="OUT"),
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

    def test_only_allowed_people_get_a_direct_message(self):
        sent = self.route('<dest callsign="Friend"/><dest callsign="Stranger"/>'
                          '<dest uid="STRANGER-UID"/><dest uid="FRIEND-UID"/>')
        self.assertEqual(sent, [("dms", "Friend"), ("dms", "FRIEND-UID")])
        self.assertEqual({sender for sender, _ in self.asked}, {42})

    def test_a_refused_message_does_not_go_to_a_group_instead(self):
        self.assertEqual(self.route('<dest callsign="Stranger"/>'), [])

    def test_anything_without_a_dest_goes_to_the_senders_groups(self):
        sent = self.route("", groups=("skitak-blue", "skitak-everyone"))
        self.assertEqual(sent, [("groups", "skitak-blue.OUT"), ("groups", "skitak-everyone.OUT")])


if __name__ == "__main__":
    unittest.main()

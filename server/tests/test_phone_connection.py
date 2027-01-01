"""Against a real RabbitMQ, with the gap in pika that loses messages held open."""
from __future__ import annotations

import time
import uuid
from threading import Event, Thread

import pika
import pytest
from pika.adapters.utils.selector_ioloop_adapter import SelectorIOServicesAdapter

from skitak.phone_connection import in_pika_thread


@pytest.fixture
def channel(monkeypatch):
    stop_watching = SelectorIOServicesAdapter.remove_writer

    def slowly(self, fd):
        time.sleep(0.02)
        return stop_watching(self, fd)

    monkeypatch.setattr(SelectorIOServicesAdapter, "remove_writer", slowly)
    opened, channels = Event(), []

    def on_open(channel):
        channels.append(channel)
        opened.set()

    connection = pika.SelectConnection(
        pika.ConnectionParameters("127.0.0.1"),
        on_open_callback=lambda c: c.channel(on_open_callback=on_open),
        on_close_callback=lambda c, _: c.ioloop.stop(),
    )
    thread = Thread(target=connection.ioloop.start, daemon=True)
    thread.start()
    assert opened.wait(10)
    yield channels[0]
    connection.ioloop.add_callback_threadsafe(connection.close)
    thread.join(10)


def test_everything_a_phone_sends_arrives(channel):
    queue = f"test-{uuid.uuid4().hex}"
    with pika.BlockingConnection(pika.ConnectionParameters("127.0.0.1")) as reader:
        inbox = reader.channel()
        inbox.queue_declare(queue, exclusive=True)
        for number in range(30):
            in_pika_thread(channel.connection.ioloop, channel.basic_publish, "", queue, str(number))
            time.sleep(0.01)
        got = []
        for _, _, body in inbox.consume(queue, auto_ack=True, inactivity_timeout=2):
            if body is None:
                break
            got.append(int(body))
            if len(got) == 30:
                break
    assert got == list(range(30))

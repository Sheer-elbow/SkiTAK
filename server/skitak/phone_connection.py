"""
Keeps what a phone sends from being lost between it and RabbitMQ.

OTS reads from a phone in one thread and runs pika, its RabbitMQ library, in
another, but sends to RabbitMQ from the first. pika doesn't allow that: if both
touch the connection at the wrong moment, it stops sending for good. The phone
still looks connected, and everything it sends is lost, an SOS included, until
RabbitMQ hangs up minutes later.

So docker/teams/patch.py makes OTS do all such work in pika's thread, through
in_pika_thread(). If that gets no answer the phone is disconnected, because it
then connects again by itself.
"""
from __future__ import annotations

from concurrent.futures import Future
from socket import SHUT_RDWR

TIMEOUT = 30  # seconds


def in_pika_thread(ioloop, work, *args) -> None:
    """Run work(*args) there and wait for it. Raises what it raises, or TimeoutError."""
    done: Future = Future()

    def run():
        try:
            done.set_result(work(*args))
        except BaseException as e:
            done.set_exception(e)

    ioloop.add_callback_threadsafe(run)
    done.result(TIMEOUT)


def hang_up(phone) -> None:
    """Disconnect a phone, which ends the thread that reads from it."""
    try:
        phone.shutdown(SHUT_RDWR)
    except OSError:
        pass  # it has already gone

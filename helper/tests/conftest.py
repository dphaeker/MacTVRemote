"""A server wired to simulated devices, driven the way the app drives it."""

import asyncio
import json

import pytest

from remote_helper.server import Server
from remote_helper.store import Store


class Client:
    """Send requests to a Server and collect its replies and events."""

    def __init__(self, path):
        self.path = path
        self.events = []
        self._replies = {}
        self._next = 0
        self.server = Server(Store(path), self._write)

    def _write(self, line):
        message = json.loads(line)
        if "event" in message:
            self.events.append(message["data"])
        else:
            self._replies[message["id"]].set_result(message)

    def send(self, method, **params):
        self._next += 1
        reply = asyncio.get_running_loop().create_future()
        self._replies[self._next] = reply
        self.server.receive(
            json.dumps({"id": self._next, "method": method, "params": params})
        )
        return reply

    async def call(self, method, **params):
        message = await asyncio.wait_for(self.send(method, **params), 15)
        assert "error" not in message, message
        return message["result"]

    async def error(self, method, **params):
        message = await asyncio.wait_for(self.send(method, **params), 15)
        return message["error"]["code"]


@pytest.fixture
async def client(tmp_path):
    client = Client(tmp_path / "devices.json")
    yield client
    await client.server.close()


async def eventually(check, timeout=3):
    deadline = asyncio.get_running_loop().time() + timeout
    while not check():
        assert asyncio.get_running_loop().time() < deadline, "condition never met"
        await asyncio.sleep(0.01)

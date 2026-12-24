"""PS5 behaviour against a stand-in console.

This checks our own logic only. The Remote Play protocol itself comes from
playdirector and can only be confirmed with a real PS5.
"""

import base64

import playdirector
import pytest

from remote_helper import ps5

from .conftest import eventually

HOST_ID = "AABBCCDDEEFF"
DEVICE = "ps5:aabbccddeeff"
ACCOUNT = "1234567890123456789"


class FakeConsole:
    def __init__(self):
        self.status_code = 200
        self.pressed = []
        self.refuse = False
        self.controllers = []

    def row(self):
        return {
            "host-type": "PS5",
            "host-id": HOST_ID,
            "host-name": "Den",
            "host-ip": "192.0.2.5",
            "status-code": self.status_code,
        }


class FakeController:
    def __init__(self, console, credentials, device):
        self.console = console
        self.credentials = credentials
        self.connected = False
        self.device = device
        console.controllers.append(self)

    async def status(self):
        return self.console.row()

    async def reconnect(self):
        if self.console.refuse or self.console.status_code != 200:
            raise playdirector.ConsoleError("refused")
        self.connected = True

    async def button(self, name, hold=0.08):
        self.console.pressed.append((name, hold))

    async def go_home(self):
        self.console.pressed.append(("HOME", 1.2))

    async def wake(self):
        self.console.status_code = 200

    async def standby(self):
        self.console.status_code = 620
        self.connected = False

    async def close(self):
        self.connected = False


@pytest.fixture
def console(monkeypatch):
    console = FakeConsole()

    async def scan(timeout=3):
        return [console.row(), {"host-type": "PS4", "host-id": "1", "host-ip": "x"}]

    async def pair_console(host, account_id, pin):
        assert base64.b64decode(account_id) == int(ACCOUNT).to_bytes(8, "little")
        if pin != "12345678":
            raise playdirector.ConsoleError("bad pin")
        return {"device_ip": host, "host_name": "Den", "host_id": HOST_ID}

    monkeypatch.setattr(playdirector, "scan", scan)
    monkeypatch.setattr(playdirector, "pair_console", pair_console)
    monkeypatch.setattr(
        playdirector,
        "ConsoleController",
        lambda credentials, idle_seconds, device_factory: FakeController(
            console, credentials, device_factory("192.0.2.5")
        ),
    )
    return console


async def pair(client):
    await client.server.ps5.scan()
    await client.call("psn_save", value=ACCOUNT)
    await client.call("pair_begin", device=DEVICE)
    await client.call("pair_finish", device=DEVICE, pin="12345678")


async def test_scan_keeps_only_ps5s(client, console):
    (device,) = await client.server.ps5.scan()
    assert device["id"] == DEVICE
    assert device["power"] == "on"
    assert not device["paired"]


async def test_pairing_needs_an_account_and_the_right_code(client, console):
    await client.server.ps5.scan()
    assert (await client.call("pair_begin", device=DEVICE))["digits"] == 8
    assert await client.error("pair_finish", device=DEVICE, pin="1") == "no_account"
    assert await client.error("psn_save", value="dave") == "bad_account"
    await client.call("psn_save", value=ACCOUNT)
    assert await client.error("pair_finish", device=DEVICE, pin="1") == "wrong_pin"
    await client.call("pair_finish", device=DEVICE, pin="12345678")
    (device,) = await client.server.ps5.scan()
    assert device["paired"]


async def test_cannot_pair_while_asleep(client, console):
    console.status_code = 620
    assert await client.error("pair_begin", device=DEVICE) == "asleep"


async def test_buttons_reach_the_console_in_order(client, console):
    await pair(client)
    replies = [
        client.send("press", device=DEVICE, button=button)
        for button in ("down", "right", "select", "back", "home")
    ]
    for reply in replies:
        assert "error" not in await reply
    assert [name for name, _ in console.pressed] == [
        "DOWN",
        "RIGHT",
        "CROSS",
        "CIRCLE",
        "HOME",
    ]
    await client.call("press", device=DEVICE, button="options", action="hold")
    assert console.pressed[-1] == ("OPTIONS", 1.0)
    assert await client.error("press", device=DEVICE, button="play_pause") == (
        "unsupported"
    )


def test_every_button_exists_in_the_library():
    assert set(ps5.BUTTONS.values()) <= playdirector.BUTTONS


async def test_connecting_to_a_sleeping_console_does_not_wake_it(client, console):
    await pair(client)
    console.status_code = 620
    state = await client.call("connect", device=DEVICE)
    assert state["power"] == "rest"
    assert not state["connected"]


async def test_wake_and_rest(client, console):
    await pair(client)
    console.status_code = 620
    await client.call("power", device=DEVICE, on=True)
    assert client.events[-1]["connected"]
    await client.call("power", device=DEVICE, on=False)
    assert console.status_code == 620
    assert client.events[-1]["power"] == "rest"


async def test_wake_that_never_happens_says_so(client, console, monkeypatch):
    await pair(client)
    console.status_code = 620

    async def ignored(self):
        pass

    monkeypatch.setattr(FakeController, "wake", ignored)
    monkeypatch.setattr(ps5, "WAKE_SECONDS", 0.1)
    assert await client.error("power", device=DEVICE, on=True) == "wake_failed"


async def test_a_dropped_session_is_reported_and_reopened(client, console):
    await pair(client)
    await client.call("press", device=DEVICE, button="up")
    console.controllers[-1].connected = False
    await eventually(lambda: client.events and not client.events[-1]["connected"])
    await client.call("press", device=DEVICE, button="up")
    assert client.events[-1]["connected"]


async def test_refused_session(client, console):
    await pair(client)
    console.refuse = True
    assert await client.error("press", device=DEVICE, button="up") == "connect_failed"


async def test_forget(client, console):
    await pair(client)
    await client.call("forget", device=DEVICE)
    assert await client.error("connect", device=DEVICE) == "not_paired"


class FakeKeyboard:
    def __init__(self):
        self.is_open = True
        self.text = None
        self.accepted = False

    def set_text(self, text):
        self.text = text

    def accept(self):
        self.accepted = True


async def test_typing(client, console):
    await pair(client)
    assert await client.error("text", device=DEVICE, text="x") == "no_text_field"
    await client.call("press", device=DEVICE, button="select")
    device = console.controllers[-1].device
    device.keyboard = FakeKeyboard()
    device._listener("old")
    assert client.events[-1]["keyboard"] and client.events[-1]["text"] == "old"
    await client.call("text", device=DEVICE, text="new")
    await client.call("text_done", device=DEVICE)
    assert device.keyboard.text == "new" and device.keyboard.accepted
    device._listener(None)
    assert not client.events[-1]["keyboard"]


async def test_typing_is_given_up_if_the_console_hangs_up(client, console):
    await pair(client)
    await client.call("press", device=DEVICE, button="up")
    controller = console.controllers[-1]
    assert controller.device.keyboard_wanted
    controller.connected = False
    await eventually(lambda: not controller.device.keyboard_wanted)
    await client.call("press", device=DEVICE, button="up")
    assert console.pressed[-1][0] == "UP"


async def test_rest_mode_does_not_give_up_typing(client, console):
    await pair(client)
    await client.call("power", device=DEVICE, on=False)
    assert not client.server.ps5._no_typing

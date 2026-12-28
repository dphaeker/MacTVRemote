"""Apple TV control against pyatv's own simulated Apple TV.

Pairing, encryption and every command go over a real local socket. The
simulator lives in the pyatv repository, not its package, so point PYATV_SOURCE
at a checkout of https://github.com/postlund/pyatv to run these.
"""

import os
import sys

import pyatv
from pyatv.conf import AppleTV, ManualService
from pyatv.const import KeyboardFocusState, OperatingSystem, Protocol
from pyatv.interface import DeviceInfo
import pytest

from .conftest import Client, eventually

SOURCE = os.environ.get("PYATV_SOURCE")
pytestmark = pytest.mark.skipif(not SOURCE, reason="PYATV_SOURCE is not set")

DEVICE = "appletv:living-room"
PIN = "1111"


@pytest.fixture
async def simulator(monkeypatch):
    import asyncio
    import importlib.util

    # Loaded by path: the checkout's package is called "tests", like ours.
    spec = importlib.util.spec_from_file_location(
        "simulated_companion", f"{SOURCE}/tests/fake_device/companion.py"
    )
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)

    state = module.FakeCompanionState()
    state.installed_apps = {"com.b": "beta", "com.a": "Alpha"}
    factory = module.FakeCompanionServiceFactory(
        state, None, asyncio.get_running_loop()
    )
    await factory.start(False)

    async def scan(loop, timeout=5, hosts=None, **kwargs):
        config = AppleTV(
            "127.0.0.1",
            "Living Room",
            device_info=DeviceInfo(
                {DeviceInfo.OPERATING_SYSTEM: OperatingSystem.TvOS}
            ),
        )
        config.add_service(
            ManualService(
                "living-room",
                Protocol.Companion,
                factory.port,
                {},
                pairing_requirement=pyatv.const.PairingRequirement.Mandatory,
            )
        )
        if state.airplay_port:
            config.add_service(
                ManualService(
                    "living-room",
                    Protocol.AirPlay,
                    state.airplay_port,
                    {"features": "0x4A7FDFD5,0xBC157FDE"},
                    pairing_requirement=pyatv.const.PairingRequirement.Mandatory,
                )
            )
        return [config]

    state.airplay_port = None
    monkeypatch.setattr(pyatv, "scan", scan)
    yield state
    await factory.cleanup()


async def pair(client):
    await client.call("pair_begin", device=DEVICE)
    return await client.call("pair_finish", device=DEVICE, pin=PIN)


@pytest.fixture
async def airplay(simulator):
    """AirPlay pairing that, like tvOS 27, needs the client's name."""
    from pyatv.auth.hap_tlv8 import TlvValue, read_tlv
    from pyatv.protocols.companion.server_auth import CompanionServerAuth
    from pyatv.support.http import (
        BasicHttpServer,
        HttpResponse,
        HttpSimpleRouter,
        http_server,
    )

    class Pairing(CompanionServerAuth, HttpSimpleRouter):
        def __init__(self):
            CompanionServerAuth.__init__(self, "Living Room")
            HttpSimpleRouter.__init__(self)
            self.code_shown_for = None
            self.reply = b""
            self.add_route("POST", "/pair-pin-start", self.start)
            self.add_route("POST", "/pair-setup", self.setup)

        def respond(self, body):
            return HttpResponse("HTTP", "1.1", 200, "OK", {}, body)

        def start(self, request):
            self.code_shown_for = request.headers.get("X-Apple-Client-Name")
            return self.respond(b"")

        def setup(self, request):
            step = int.from_bytes(read_tlv(request.body)[TlvValue.SeqNo], "little")
            getattr(self, f"_m{step}_setup")(read_tlv(request.body))
            return self.respond(self.reply)

        def send_to_client(self, frame_type, data):
            self.reply = data["_pd"]

        def enable_encryption(self, output_key, input_key):
            pass

    pairing = Pairing()
    server, simulator.airplay_port = await http_server(
        lambda: BasicHttpServer(pairing)
    )
    yield pairing
    server.close()


async def pair_over_airplay(client):
    await client.call("pair_begin", device=DEVICE, service="airplay_first")
    return await client.call("pair_finish", device=DEVICE, pin=PIN)


async def test_airplay_pairing_also_covers_companion(client, simulator, airplay):
    assert await pair_over_airplay(client) == {"next": None}
    assert airplay.code_shown_for == "MacTVRemote"
    saved = client.server.appletv._store.device(DEVICE)["credentials"]
    assert saved["AirPlay"] == saved["Companion"]


async def test_airplay_pairing_alone_when_companion_refuses(
    client, simulator, airplay, monkeypatch
):
    async def refuse(*args, **kwargs):
        raise pyatv.exceptions.AuthenticationError("no")

    monkeypatch.setattr(pyatv, "connect", refuse)
    assert await pair_over_airplay(client) == {"next": None}
    saved = client.server.appletv._store.device(DEVICE)["credentials"]
    assert list(saved) == ["AirPlay"]


async def test_pair_then_connect(client, simulator):
    (device,) = await client.server.appletv.scan()
    assert device["id"] == DEVICE and not device["paired"]
    assert await pair(client) == {"next": None}
    assert simulator.has_paired
    state = await client.call("connect", device=DEVICE)
    assert state["connected"] and state["power"] == "on"
    (device,) = await client.server.appletv.scan()
    assert device["paired"]


async def test_wrong_code(client, simulator):
    await client.call("pair_begin", device=DEVICE)
    assert await client.error("pair_finish", device=DEVICE, pin="9999") == "wrong_pin"
    assert await client.error("connect", device=DEVICE) == "not_paired"
    await pair(client)


@pytest.mark.parametrize(
    "button,expected",
    [
        ("up", "up"),
        ("down", "down"),
        ("left", "left"),
        ("right", "right"),
        ("select", "select"),
        ("back", "menu"),
        ("home", "home"),
        ("play_pause", "play_pause"),
        ("next", "next"),
        ("previous", "previous"),
        ("volume_up", "volume_up"),
        ("volume_down", "volume_down"),
        ("control_center", "control_center"),
    ],
)
async def test_buttons(client, simulator, button, expected):
    await pair(client)
    await client.call("press", device=DEVICE, button=button)
    assert simulator.latest_button == expected


async def test_hold_skip_and_unknown_button(client, simulator):
    await pair(client)
    await client.call("press", device=DEVICE, button="select", action="hold")
    assert simulator.latest_button == "select"
    before = simulator.duration
    await client.call("press", device=DEVICE, button="skip_forward")
    assert simulator.duration == before + 10
    assert await client.error("press", device=DEVICE, button="square") == "unsupported"


async def test_apps(client, simulator):
    await pair(client)
    apps = await client.call("apps", device=DEVICE)
    assert [app["name"] for app in apps] == ["Alpha", "beta"]
    await client.call("launch", device=DEVICE, app="com.b")
    assert simulator.active_app == "com.b"


async def test_power(client, simulator):
    await pair(client)
    await client.call("power", device=DEVICE, on=False)
    assert not simulator.powered_on
    await client.call("power", device=DEVICE, on=True)
    assert simulator.powered_on


async def test_typing(client, simulator):
    await pair(client)
    simulator.rti_text = "sev"
    await client.call("connect", device=DEVICE)
    await eventually(lambda: client.events[-1]["keyboard"])
    assert client.events[-1]["text"] == "sev"

    for text in ("seve", "sever", "sev", "dark", ""):
        await client.call("text", device=DEVICE, text=text)
        # Typing is sent without a reply, so give it a moment to arrive.
        await eventually(lambda: simulator.rti_text == text)
    assert all(event["keyboard"] for event in client.events[-1:])

    simulator.rti_focus_state = KeyboardFocusState.Unfocused
    await eventually(lambda: client.events[-1]["keyboard"] is False)
    assert client.events[-1]["text"] is None
    assert await client.error("text", device=DEVICE, text="x") == "no_text_field"


async def test_reconnects_after_the_connection_drops(client, simulator):
    await pair(client)
    await client.call("connect", device=DEVICE)
    simulator.clients[0].transport.close()
    await eventually(lambda: client.events[-1]["connected"] is False)
    # The simulator forgets to end the typing session when a client vanishes.
    simulator.rti_session_uuid = None
    await client.call("press", device=DEVICE, button="up")
    assert simulator.latest_button == "up"


async def test_pairing_survives_a_restart(client, simulator):
    await pair(client)
    restarted = Client(client.path)
    await restarted.call("press", device=DEVICE, button="left")
    assert simulator.latest_button == "left"
    await restarted.server.close()


async def test_forget(client, simulator):
    await pair(client)
    await client.call("forget", device=DEVICE)
    assert await client.error("press", device=DEVICE, button="up") == "not_paired"

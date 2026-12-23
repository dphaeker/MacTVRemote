import json
import stat

from .conftest import Client


async def test_unknown_method_and_malformed_lines_do_not_stop_the_server(
    client, monkeypatch
):
    client.server.receive("not json")
    client.server.receive("[]")
    assert await client.error("nonsense", device="appletv:x") == "unsupported"
    assert await client.error("apps", device="ps5:x") == "unsupported"
    assert await client.error("press", device="appletv:x", button="up") == "not_paired"
    assert await client.error("press", device="ps5:x", button="up") == "not_paired"


async def test_scan_lists_saved_devices_that_are_offline(client, monkeypatch):
    async def nothing(address=None):
        return []

    monkeypatch.setattr(client.server.appletv, "scan", nothing)
    monkeypatch.setattr(client.server.ps5, "scan", nothing)
    client.server._store.save_device(
        "ps5:abc",
        {
            "kind": "ps5",
            "name": "Den",
            "model": "PlayStation 5",
            "address": "192.0.2.5",
            "credentials": {},
        },
    )
    (device,) = await client.call("scan")
    assert device["name"] == "Den"
    assert device["paired"] and not device["online"]
    assert "credentials" not in device


async def test_one_failed_search_does_not_hide_the_other(client, monkeypatch):
    async def broken(address=None):
        raise OSError("port in use")

    async def found(address=None):
        return [{"id": "ps5:abc", "name": "Den"}]

    monkeypatch.setattr(client.server.appletv, "scan", broken)
    monkeypatch.setattr(client.server.ps5, "scan", found)
    assert [device["id"] for device in await client.call("scan")] == ["ps5:abc"]
    monkeypatch.setattr(client.server.ps5, "scan", broken)
    assert await client.error("scan") == "scan_failed"


async def test_pairings_are_private_and_survive_a_restart(client):
    client.server._store.save_setting("psn_account_id", "secret")
    assert stat.S_IMODE(client.path.stat().st_mode) == 0o600
    assert json.loads(client.path.read_text())["settings"]
    assert (await Client(client.path).call("psn_status"))["signed_in"]

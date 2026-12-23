"""PS5 menu control through playdirector (Remote Play, without video)."""

from __future__ import annotations

import asyncio
import ipaddress
import logging
from typing import Any, Callable

import playdirector
from pyremoteplay import oauth

from .errors import HelperError
from .store import Store

_LOGGER = logging.getLogger(__name__)

STATUS_ON = 200
STATUS_REST = 620
HOLD_SECONDS = 1.0
WAKE_SECONDS = 45
# The PS5 can't enter rest mode by itself while a session is open, so let go
# of it after a few idle minutes. The next button press reconnects.
IDLE_SECONDS = 300

BUTTONS = {
    "up": "UP",
    "down": "DOWN",
    "left": "LEFT",
    "right": "RIGHT",
    "select": "CROSS",
    "back": "CIRCLE",
    "triangle": "TRIANGLE",
    "square": "SQUARE",
    "l1": "L1",
    "r1": "R1",
    "l2": "L2",
    "r2": "R2",
    "options": "OPTIONS",
    "create": "SHARE",
    "touchpad": "TOUCHPAD",
    "control_center": "PS",
}

Emit = Callable[[str, dict], None]


def _power(status: dict) -> str:
    return {STATUS_ON: "on", STATUS_REST: "rest"}.get(
        status.get("status-code"), "unknown"
    )


class PS5Backend:
    """All PS5 operations. Device IDs look like ``ps5:<host id>``."""

    kind = "ps5"

    def __init__(self, store: Store, emit: Emit) -> None:
        self._store = store
        self._emit = emit
        self._found: dict[str, dict] = {}
        self._controllers: dict[str, playdirector.ConsoleController] = {}
        self._watchers: dict[str, asyncio.Task] = {}
        # Discovery always uses the same local UDP port, so run one at a time.
        self._discovery = asyncio.Lock()

    async def scan(self, address: str | None = None) -> list[dict]:
        async with self._discovery:
            if address:
                device = playdirector.console.RPDevice(address, fetch_media=False)
                status = await device.async_get_status()
                rows = [status] if status else []
            else:
                rows = await playdirector.scan(timeout=3)
        found = []
        for row in rows:
            if row.get("host-type") != "PS5" or not row.get("host-id"):
                continue
            host_id = playdirector.console.normalize_host_id(row["host-id"])
            device_id = f"ps5:{host_id}"
            self._found[device_id] = row
            found.append(
                {
                    "id": device_id,
                    "kind": self.kind,
                    "name": row.get("host-name") or "PS5",
                    "model": "PlayStation 5",
                    "address": row["host-ip"],
                    "paired": self._store.device(device_id) is not None,
                    "power": _power(row),
                }
            )
        return found

    # PlayStation account

    def login_url(self) -> str:
        return oauth.get_login_url()

    def has_account(self) -> bool:
        return self._store.setting("psn_account_id") is not None

    async def save_account(self, value: str) -> None:
        """Accept the page address from the Sony sign-in, or an account ID."""
        value = value.strip()
        if value.startswith("https://"):
            account = await oauth.async_get_user_account(value)
            if not account:
                raise HelperError(
                    "bad_account",
                    "Sony didn't accept that address. Sign in again and copy the "
                    "whole address of the page that says \"redirect\".",
                )
            value = account["user_rpid"]
        try:
            account_id = playdirector.account_id_to_base64(value)
        except ValueError as error:
            raise HelperError(
                "bad_account", "That isn't a sign-in address or an account ID."
            ) from error
        self._store.save_setting("psn_account_id", account_id)

    # Pairing

    async def pair_begin(self, device_id: str, service: str | None) -> dict:
        if device_id not in self._found:
            await self.scan()
        status = self._found.get(device_id)
        if status is None:
            raise HelperError(
                "not_found", "Can't find this PS5. Turn it on, then search again."
            )
        if status.get("status-code") != STATUS_ON:
            raise HelperError("asleep", "Turn the PS5 on before pairing.")
        return {"digits": 8}

    async def pair_finish(self, device_id: str, params: dict) -> dict:
        account_id = self._store.setting("psn_account_id")
        if account_id is None:
            raise HelperError("no_account", "Sign in to PlayStation Network first.")
        status = self._found.get(device_id)
        if status is None:
            raise HelperError("not_found", "Search for the PS5 again, then pair.")
        try:
            async with self._discovery:
                credentials = await playdirector.pair_console(
                    status["host-ip"], account_id, str(params["pin"])
                )
        except (playdirector.ConsoleError, ValueError, TimeoutError, OSError) as error:
            raise HelperError(
                "wrong_pin",
                "The PS5 didn't accept that. Check that you signed in with the same "
                "account that's on the PS5, then get a new code and try again.",
            ) from error
        await self._drop(device_id)
        self._store.save_device(
            device_id,
            {
                "kind": self.kind,
                "name": credentials.get("host_name") or "PS5",
                "model": "PlayStation 5",
                "address": credentials["device_ip"],
                "credentials": credentials,
            },
        )
        return {"next": None}

    async def pair_cancel(self, device_id: str) -> None:
        """Nothing is held open while the PS5 shows its code."""

    # Connection

    def _controller(self, device_id: str) -> playdirector.ConsoleController:
        if device_id not in self._controllers:
            record = self._store.device(device_id)
            if record is None:
                raise HelperError("not_paired", "Pair this PS5 first.")
            credentials = dict(record["credentials"])
            if device_id in self._found:
                credentials["device_ip"] = self._found[device_id]["host-ip"]
            self._controllers[device_id] = playdirector.ConsoleController(
                credentials, idle_seconds=IDLE_SECONDS
            )
        return self._controllers[device_id]

    def _state(self, device_id: str, power: str) -> dict:
        controller = self._controllers.get(device_id)
        return {
            "id": device_id,
            "connected": bool(controller and controller.connected),
            "power": power,
            "playing": None,
            "keyboard": False,
        }

    async def _status(self, controller: Any) -> dict:
        async with self._discovery:
            return await controller.status()

    async def connect(self, device_id: str) -> dict:
        """Report the PS5's state, opening a session only if it's awake."""
        controller = self._controller(device_id)
        status = await self._status(controller)
        if status.get("status-code") == STATUS_ON:
            await self._ensure(device_id, controller)
        state = self._state(device_id, _power(status))
        self._emit("state", state)
        return state

    async def _ensure(self, device_id: str, controller: Any) -> None:
        if controller.connected:
            return
        try:
            async with self._discovery:
                await controller.reconnect()
        except (playdirector.ConsoleError, TimeoutError, OSError) as error:
            session = getattr(controller.device, "session", None)
            _LOGGER.info("PS5 session failed: %s", getattr(session, "error", error))
            raise HelperError(
                "connect_failed",
                "Couldn't connect to the PS5. Check that it's on, Remote Play is "
                "enabled, and no other Remote Play app is connected.",
            ) from error
        self._emit("state", self._state(device_id, "on"))
        watcher = self._watchers.get(device_id)
        if watcher is None or watcher.done():
            self._watchers[device_id] = asyncio.create_task(
                self._watch(device_id, controller)
            )

    async def _watch(self, device_id: str, controller: Any) -> None:
        """Tell the app when the session ends, for example after going idle."""
        while controller.connected:
            await asyncio.sleep(1)
        self._emit("state", self._state(device_id, "unknown"))

    async def _drop(self, device_id: str) -> None:
        watcher = self._watchers.pop(device_id, None)
        if watcher:
            watcher.cancel()
        controller = self._controllers.pop(device_id, None)
        if controller:
            await controller.close()

    async def disconnect(self, device_id: str) -> None:
        await self._drop(device_id)

    async def forget(self, device_id: str) -> None:
        await self._drop(device_id)
        self._store.remove_device(device_id)

    # Control

    async def press(self, device_id: str, button: str, action: str) -> None:
        if button != "home" and button not in BUTTONS:
            raise HelperError("unsupported", "The PS5 doesn't have that button.")
        controller = self._controller(device_id)
        await self._ensure(device_id, controller)
        if button == "home":
            await controller.go_home()
        elif action == "hold":
            await controller.button(BUTTONS[button], hold=HOLD_SECONDS)
        else:
            await controller.button(BUTTONS[button])

    async def power(self, device_id: str, on: bool) -> None:
        controller = self._controller(device_id)
        if on:
            await self._wake(device_id, controller)
        else:
            await self._ensure(device_id, controller)
            try:
                await controller.standby()
            except (playdirector.ConsoleError, TimeoutError) as error:
                raise HelperError(
                    "standby_failed", "The PS5 didn't go into rest mode."
                ) from error
            self._emit("state", self._state(device_id, "rest"))

    async def _wake(self, device_id: str, controller: Any) -> None:
        async with self._discovery:
            await controller.wake()
        deadline = asyncio.get_running_loop().time() + WAKE_SECONDS
        while asyncio.get_running_loop().time() < deadline:
            status = await self._status(controller)
            if status.get("status-code") == STATUS_ON:
                await self._ensure(device_id, controller)
                return
            await asyncio.sleep(1)
        raise HelperError(
            "wake_failed",
            "The PS5 didn't wake up. In its Settings > System > Power Saving > "
            "Features Available in Rest Mode, turn on Stay Connected to the Internet "
            "and Enable Turning On PS5 from Network.",
        )

    async def close(self) -> None:
        for device_id in list(self._controllers):
            await self._drop(device_id)

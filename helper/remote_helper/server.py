"""JSON-lines server the app talks to over stdin and stdout.

Request:  {"id": 1, "method": "press", "params": {"device": "...", ...}}
Response: {"id": 1, "result": ...} or {"id": 1, "error": {"code", "message"}}
Event:    {"event": "state", "data": {...}}
"""

from __future__ import annotations

import asyncio
import json
import logging
from typing import Any, Callable

from .appletv import AppleTVBackend
from .errors import HelperError
from .ps5 import PS5Backend
from .store import Store

_LOGGER = logging.getLogger(__name__)

# Commands whose order matters: they run one after another for each device.
ORDERED = {"press", "text", "text_done", "launch", "power"}


class Server:
    """Dispatch requests to the backend that owns each device."""

    def __init__(self, store: Store, write: Callable[[str], None]) -> None:
        self._store = store
        self._write = write
        self.appletv = AppleTVBackend(store, self.emit)
        self.ps5 = PS5Backend(store, self.emit)
        self._backends = {"appletv": self.appletv, "ps5": self.ps5}
        self._queues: dict[str, asyncio.Lock] = {}
        self._tasks: set[asyncio.Task] = set()

    def emit(self, event: str, data: dict) -> None:
        self._send({"event": event, "data": data})

    def _send(self, message: dict) -> None:
        self._write(json.dumps(message) + "\n")

    def receive(self, line: str) -> None:
        """Start handling one request line."""
        try:
            request = json.loads(line)
            request_id, method = request["id"], request["method"]
        except (ValueError, KeyError, TypeError):
            _LOGGER.error("Ignoring malformed request")
            return
        task = asyncio.create_task(
            self._handle(request_id, method, request.get("params") or {})
        )
        self._tasks.add(task)
        task.add_done_callback(self._tasks.discard)

    async def _handle(self, request_id: int, method: str, params: dict) -> None:
        try:
            if method in ORDERED:
                lock = self._queues.setdefault(params["device"], asyncio.Lock())
                async with lock:
                    result = await self._call(method, params)
            else:
                result = await self._call(method, params)
        except HelperError as error:
            self._send(
                {
                    "id": request_id,
                    "error": {"code": error.code, "message": error.message},
                }
            )
        except Exception as error:  # Keep serving whatever a library raises.
            _LOGGER.exception("%s failed", method)
            self._send(
                {
                    "id": request_id,
                    "error": {
                        "code": "failed",
                        "message": f"That didn't work ({type(error).__name__}).",
                    },
                }
            )
        else:
            self._send({"id": request_id, "result": result})

    async def _call(self, method: str, params: dict) -> Any:
        if method == "scan":
            return await self._scan(params.get("address"))
        if method == "psn_status":
            return {
                "signed_in": self.ps5.has_account(),
                "login_url": self.ps5.login_url(),
            }
        if method == "psn_save":
            return await self.ps5.save_account(params["value"])

        device_id = params["device"]
        backend = self._backends[device_id.split(":", 1)[0]]
        if method == "pair_begin":
            return await backend.pair_begin(device_id, params.get("service"))
        if method == "pair_finish":
            return await backend.pair_finish(device_id, params)
        if method == "press":
            return await backend.press(
                device_id, params["button"], params.get("action", "tap")
            )
        if method == "power":
            return await backend.power(device_id, params["on"])
        if method == "text":
            return await backend.text(device_id, params["text"])
        if method == "text_done" and backend is self.ps5:
            return await self.ps5.text_done(device_id)
        if method in ("pair_cancel", "connect", "disconnect", "forget"):
            return await getattr(backend, method)(device_id)
        if backend is self.appletv:
            if method == "apps":
                return await self.appletv.apps(device_id)
            if method == "launch":
                return await self.appletv.launch(device_id, params["app"])
        raise HelperError("unsupported", "This device doesn't support that.")

    async def _scan(self, address: str | None) -> list[dict]:
        """Devices on the network, plus saved ones that didn't answer."""
        results = await asyncio.gather(
            *(backend.scan(address) for backend in self._backends.values()),
            return_exceptions=True,
        )
        devices: dict[str, dict] = {}
        for result in results:
            if isinstance(result, BaseException):
                _LOGGER.error("Scan failed", exc_info=result)
                continue
            for device in result:
                devices[device["id"]] = {**device, "online": True}
        if all(isinstance(result, BaseException) for result in results):
            raise HelperError("scan_failed", "Couldn't search the network.")
        for device_id, record in self._store.devices.items():
            devices.setdefault(
                device_id,
                {
                    "id": device_id,
                    "kind": record["kind"],
                    "name": record["name"],
                    "model": record["model"],
                    "address": record["address"],
                    "paired": True,
                    "power": "unknown",
                    "online": False,
                },
            )
        return sorted(devices.values(), key=lambda device: device["name"].casefold())

    async def close(self) -> None:
        for task in list(self._tasks):
            task.cancel()
        await asyncio.gather(*self._tasks, return_exceptions=True)
        for backend in self._backends.values():
            await backend.close()

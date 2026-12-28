"""Apple TV control through pyatv."""

from __future__ import annotations

import asyncio
from copy import deepcopy
import logging
from typing import Any, Callable

import pyatv
from pyatv import exceptions
from pyatv.const import (
    DeviceState,
    FeatureName,
    FeatureState,
    InputAction,
    KeyboardFocusState,
    OperatingSystem,
    PairingRequirement,
    PowerState,
    Protocol,
)
from pyatv.interface import (
    DeviceListener,
    KeyboardListener,
    PowerListener,
    PushListener,
)

from . import airplay_name
from .errors import HelperError
from .store import Store

_LOGGER = logging.getLogger(__name__)

SCAN_SECONDS = 4
CHECK_SECONDS = 10
CLIENT_NAME = "MacTVRemote"
airplay_name.install(CLIENT_NAME)

# Buttons that take a tap/hold action, and the pyatv method behind each.
ACTION_BUTTONS = {
    "up": "up",
    "down": "down",
    "left": "left",
    "right": "right",
    "select": "select",
    "back": "menu",
    "home": "home",
}
PLAIN_BUTTONS = {
    "play_pause": "play_pause",
    "next": "next",
    "previous": "previous",
    "skip_forward": "skip_forward",
    "skip_backward": "skip_backward",
    "volume_up": "volume_up",
    "volume_down": "volume_down",
    "control_center": "control_center",
}

Emit = Callable[[str, dict], None]


class AppleTVSession(DeviceListener, PowerListener, PushListener, KeyboardListener):
    """One live connection; forwards pyatv callbacks as state events."""

    def __init__(self, device_id: str, atv: Any, emit: Emit) -> None:
        self.device_id = device_id
        self.atv = atv
        self._emit = emit
        self.closed = False
        self.playing: dict | None = None
        self.keyboard = False
        self.text: str | None = None
        self._reading: asyncio.Task | None = None

        atv.listener = self
        if self._available(FeatureName.PowerState):
            atv.power.listener = self
        if self._available(FeatureName.TextFocusState):
            atv.keyboard.listener = self
            if atv.keyboard.text_focus_state == KeyboardFocusState.Focused:
                self._keyboard_opened()
        if self._available(FeatureName.PushUpdates):
            atv.push_updater.listener = self
            atv.push_updater.start()

    def _available(self, feature: FeatureName) -> bool:
        return self.atv.features.in_state(
            [FeatureState.Available, FeatureState.Unknown], feature
        )

    def state(self) -> dict:
        power = "unknown"
        if not self.closed and self._available(FeatureName.PowerState):
            power = {PowerState.On: "on", PowerState.Off: "off"}.get(
                self.atv.power.power_state, "unknown"
            )
        return {
            "id": self.device_id,
            "connected": not self.closed,
            "power": power,
            "playing": self.playing,
            "keyboard": self.keyboard,
            "text": self.text,
        }

    def publish(self) -> None:
        self._emit("state", self.state())

    def close(self) -> None:
        """Close on our own initiative, without reporting a lost connection."""
        if not self.closed:
            self.closed = True
            self._keyboard_closed()
            self.atv.close()

    def _lost(self) -> None:
        if not self.closed:
            self.closed = True
            self.playing = None
            self._keyboard_closed()
            self.atv.close()
            self.publish()

    # pyatv callbacks

    def connection_lost(self, exception: Exception) -> None:
        _LOGGER.info("Apple TV connection lost: %s", exception)
        self._lost()

    def connection_closed(self) -> None:
        self._lost()

    def powerstate_update(self, old_state: PowerState, new_state: PowerState) -> None:
        self.publish()

    def focusstate_update(
        self, old_state: KeyboardFocusState, new_state: KeyboardFocusState
    ) -> None:
        if new_state == KeyboardFocusState.Focused:
            self._keyboard_opened()
        else:
            self._keyboard_closed()
            self.publish()

    def _keyboard_opened(self) -> None:
        self._keyboard_closed()
        self._reading = asyncio.create_task(self._read_text())

    def _keyboard_closed(self) -> None:
        if self._reading:
            self._reading.cancel()
            self._reading = None
        self.keyboard = False
        self.text = None

    async def _read_text(self) -> None:
        """Announce the text field only once we know what's already in it."""
        try:
            text = await self.atv.keyboard.text_get()
        except Exception as error:  # Typing still works without it.
            _LOGGER.info("Couldn't read the text field: %s", error)
            text = None
        if not self.closed:
            self.keyboard = True
            self.text = text or ""
            self.publish()

    def playstatus_update(self, updater: Any, playstatus: Any) -> None:
        if playstatus.device_state in (DeviceState.Idle, DeviceState.Stopped):
            self.playing = None
        else:
            app = None
            if self._available(FeatureName.App) and self.atv.metadata.app:
                app = self.atv.metadata.app.name
            self.playing = {
                "title": playstatus.title,
                "artist": playstatus.artist or playstatus.series_name,
                "app": app,
                "paused": playstatus.device_state == DeviceState.Paused,
                "position": playstatus.position,
                "duration": playstatus.total_time,
            }
        self.publish()

    def playstatus_error(self, updater: Any, exception: Exception) -> None:
        _LOGGER.info("Now playing updates stopped: %s", exception)
        self.playing = None
        self.publish()


class AppleTVBackend:
    """All Apple TV operations. Device IDs look like ``appletv:<identifier>``."""

    kind = "appletv"

    def __init__(self, store: Store, emit: Emit) -> None:
        self._store = store
        self._emit = emit
        self._configs: dict[str, Any] = {}
        self._sessions: dict[str, AppleTVSession] = {}
        self._pairings: dict[str, tuple[Any, Protocol]] = {}
        self._locks: dict[str, asyncio.Lock] = {}

    async def scan(self, address: str | None = None) -> list[dict]:
        hosts = [address] if address else None
        configs = await pyatv.scan(
            asyncio.get_running_loop(), timeout=SCAN_SECONDS, hosts=hosts
        )
        found = []
        for config in configs:
            if (
                config.device_info.operating_system != OperatingSystem.TvOS
                or not config.identifier
                or config.get_service(Protocol.Companion) is None
            ):
                continue
            device_id = self._known_id(config) or f"appletv:{config.identifier}"
            self._configs[device_id] = config
            found.append(
                {
                    "id": device_id,
                    "kind": self.kind,
                    "name": config.name,
                    "model": config.device_info.model_str,
                    "address": str(config.address),
                    "paired": self._store.device(device_id) is not None,
                    "power": "unknown",
                }
            )
        return found

    def _known_id(self, config: Any) -> str | None:
        """Match a saved device even if pyatv now prefers another identifier."""
        for device_id, record in self._store.devices.items():
            if record["kind"] == self.kind and set(record["identifiers"]) & set(
                config.all_identifiers
            ):
                return device_id
        return None

    async def _config(self, device_id: str, refresh: bool = False) -> Any:
        if refresh or device_id not in self._configs:
            self._configs.pop(device_id, None)
            await self.scan()
            record = self._store.device(device_id)
            if device_id not in self._configs and record:
                # Multicast may be blocked; ask the last known address directly.
                await self.scan(record["address"])
        if device_id not in self._configs:
            raise HelperError(
                "not_found",
                "Can't find this Apple TV. Check that it's plugged in and on the "
                "same network as your Mac.",
            )
        return self._configs[device_id]

    # Pairing

    async def pair_begin(self, device_id: str, service: str | None) -> dict:
        """Ask the TV to show a code.

        The usual service is Companion. "airplay" adds now-playing details to a
        paired TV. "airplay_first" pairs from scratch over AirPlay, for TVs that
        accept a Companion request but never show its code.
        """
        protocol = Protocol.AirPlay if service else Protocol.Companion
        await self.pair_cancel(device_id)
        config = await self._config(device_id)
        details = config.get_service(protocol)
        if details is None or details.pairing in (
            PairingRequirement.Disabled,
            PairingRequirement.Unsupported,
        ):
            raise HelperError(
                "pairing_disabled",
                "This Apple TV isn't accepting new remotes. On the Apple TV, open "
                "Settings > AirPlay and Apple Home and set Allow Access to Anyone "
                "on the Same Network.",
            )
        pairing = await pyatv.pair(
            config, protocol, asyncio.get_running_loop(), name=CLIENT_NAME
        )
        try:
            await pairing.begin()
        except Exception as error:
            await pairing.close()
            raise HelperError(
                "pairing_failed",
                "The Apple TV refused to start pairing. Wait a minute, then try again.",
            ) from error
        self._pairings[device_id] = (pairing, protocol)
        return {"digits": 4}

    async def pair_finish(self, device_id: str, params: dict) -> dict:
        if device_id not in self._pairings:
            raise HelperError("no_pairing", "Start pairing again to get a new code.")
        pairing, protocol = self._pairings.pop(device_id)
        try:
            pairing.pin(int(params["pin"]))
            await pairing.finish()
            if not pairing.has_paired:
                raise exceptions.PairingError("not paired")
            credentials = pairing.service.credentials
        except (exceptions.PairingError, exceptions.AuthenticationError) as error:
            raise HelperError(
                "wrong_pin", "That code didn't work. Start again to get a new code."
            ) from error
        finally:
            await pairing.close()

        config = self._configs[device_id]
        record = self._store.device(device_id) or {"credentials": {}}
        record.update(
            kind=self.kind,
            name=config.name,
            model=config.device_info.model_str,
            address=str(config.address),
            identifiers=config.all_identifiers,
        )
        record["credentials"][protocol.name] = credentials
        if (
            protocol == Protocol.AirPlay
            and Protocol.Companion.name not in record["credentials"]
            and await self._companion_accepts(config, credentials)
        ):
            record["credentials"][Protocol.Companion.name] = credentials
        self._store.save_device(device_id, record)
        await self.disconnect(device_id)

        airplay = config.get_service(Protocol.AirPlay)
        offer_airplay = (
            protocol == Protocol.Companion
            and airplay is not None
            and airplay.pairing == PairingRequirement.Mandatory
            and Protocol.AirPlay.name not in record["credentials"]
        )
        return {"next": "airplay" if offer_airplay else None}

    async def _companion_accepts(self, config: Any, credentials: str) -> bool:
        """Check whether an AirPlay pairing also works for Companion.

        Apple TVs keep one list of paired remotes, so it normally does. Without
        it the buttons still work over AirPlay, but not apps or typing.
        """
        config = deepcopy(config)
        config.get_service(Protocol.AirPlay).credentials = None
        config.set_credentials(Protocol.Companion, credentials)
        try:
            atv = await asyncio.wait_for(
                pyatv.connect(config, asyncio.get_running_loop()), CHECK_SECONDS
            )
        except Exception as error:
            _LOGGER.warning("Companion didn't accept the AirPlay pairing: %s", error)
            return False
        atv.close()
        return True

    async def pair_cancel(self, device_id: str) -> None:
        pairing = self._pairings.pop(device_id, None)
        if pairing:
            await pairing[0].close()

    # Connection

    async def connect(self, device_id: str) -> dict:
        session = await self._session(device_id)
        return session.state()

    async def _session(self, device_id: str) -> AppleTVSession:
        async with self._locks.setdefault(device_id, asyncio.Lock()):
            session = self._sessions.get(device_id)
            if session and not session.closed:
                return session
            record = self._store.device(device_id)
            if record is None:
                raise HelperError("not_paired", "Pair this Apple TV first.")
            try:
                atv = await self._open(device_id, record, refresh=False)
            except (OSError, exceptions.ConnectionFailedError):
                # The address or port has probably changed since the last scan.
                atv = await self._open(device_id, record, refresh=True)
            session = AppleTVSession(device_id, atv, self._emit)
            self._sessions[device_id] = session
            session.publish()
            return session

    async def _open(self, device_id: str, record: dict, refresh: bool) -> Any:
        config = await self._config(device_id, refresh)
        for name, credentials in record["credentials"].items():
            config.set_credentials(Protocol[name], credentials)
        try:
            return await pyatv.connect(config, asyncio.get_running_loop())
        except exceptions.AuthenticationError as error:
            raise HelperError(
                "not_paired",
                "The Apple TV no longer accepts this Mac. Forget it, then pair again.",
            ) from error

    async def disconnect(self, device_id: str) -> None:
        session = self._sessions.pop(device_id, None)
        if session:
            session.close()

    async def forget(self, device_id: str) -> None:
        await self.pair_cancel(device_id)
        await self.disconnect(device_id)
        self._store.remove_device(device_id)

    # Control

    async def press(self, device_id: str, button: str, action: str) -> None:
        session = await self._session(device_id)
        remote = session.atv.remote_control
        if button in ACTION_BUTTONS:
            method = getattr(remote, ACTION_BUTTONS[button])
            kind = InputAction.Hold if action == "hold" else InputAction.SingleTap
            await method(action=kind)
        elif button in PLAIN_BUTTONS:
            await getattr(remote, PLAIN_BUTTONS[button])()
        else:
            raise HelperError("unsupported", "The Apple TV doesn't have that button.")

    async def power(self, device_id: str, on: bool) -> None:
        session = await self._session(device_id)
        if on:
            await session.atv.power.turn_on()
        else:
            await session.atv.power.turn_off()

    async def apps(self, device_id: str) -> list[dict]:
        session = await self._session(device_id)
        if not session.atv.features.in_state(
            [FeatureState.Available, FeatureState.Unknown], FeatureName.AppList
        ):
            return []
        apps = await session.atv.apps.app_list()
        return sorted(
            ({"id": app.identifier, "name": app.name} for app in apps),
            key=lambda app: (app["name"] or "").casefold(),
        )

    async def launch(self, device_id: str, app_id: str) -> None:
        session = await self._session(device_id)
        await session.atv.apps.launch_app(app_id)

    async def text(self, device_id: str, text: str) -> None:
        session = await self._session(device_id)
        if session.atv.keyboard.text_focus_state != KeyboardFocusState.Focused:
            raise HelperError(
                "no_text_field", "Select a text field on the Apple TV first."
            )
        keyboard = session.atv.keyboard
        current = await keyboard.text_get() or ""
        # Adding to the end avoids a flash of empty text, and a new search, for
        # every letter.
        if text != current and text.startswith(current):
            await keyboard.text_append(text[len(current) :])
        elif text != current:
            await keyboard.text_set(text)
        session.text = text

    async def close(self) -> None:
        for device_id in list(self._pairings):
            await self.pair_cancel(device_id)
        for device_id in list(self._sessions):
            await self.disconnect(device_id)

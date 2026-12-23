"""Saved pairings, kept in one JSON file only the current user can read."""

from __future__ import annotations

import json
import os
from pathlib import Path
import tempfile
from typing import Any


class Store:
    """Load and save paired devices."""

    def __init__(self, path: Path) -> None:
        self.path = path
        self._data: dict[str, Any] = {"devices": {}, "settings": {}}
        if path.exists():
            loaded = json.loads(path.read_text())
            self._data["devices"].update(loaded.get("devices", {}))
            self._data["settings"].update(loaded.get("settings", {}))

    @property
    def devices(self) -> dict[str, dict]:
        return self._data["devices"]

    def device(self, device_id: str) -> dict | None:
        return self._data["devices"].get(device_id)

    def save_device(self, device_id: str, record: dict) -> None:
        self._data["devices"][device_id] = record
        self._write()

    def remove_device(self, device_id: str) -> None:
        if self._data["devices"].pop(device_id, None) is not None:
            self._write()

    def setting(self, key: str) -> Any:
        return self._data["settings"].get(key)

    def save_setting(self, key: str, value: Any) -> None:
        self._data["settings"][key] = value
        self._write()

    def _write(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        # mkstemp creates the file with mode 0600; replace() keeps it that way
        # and never leaves a half-written file behind.
        handle, temporary = tempfile.mkstemp(dir=self.path.parent)
        try:
            with os.fdopen(handle, "w") as file:
                json.dump(self._data, file, indent=2)
            os.replace(temporary, self.path)
        except BaseException:
            os.unlink(temporary)
            raise

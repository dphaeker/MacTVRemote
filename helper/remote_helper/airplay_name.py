"""Send this app's name when pairing over AirPlay.

tvOS 27 won't show a code for a client that doesn't say its name, and pyatv
0.18.0 doesn't. Remove this once pyatv includes the same change:
https://github.com/postlund/pyatv/pull/2894
"""

from __future__ import annotations

from typing import Any

from pyatv.protocols.airplay import pairing

_pair_setup = pairing.pair_setup


class NamedConnection:
    """The part of pyatv's HttpConnection that pairing uses, plus our name."""

    def __init__(self, http: Any, name: str) -> None:
        self._http = http
        self._name = name

    async def post(self, path: str, headers: Any = None, **kwargs: Any) -> Any:
        headers = {**(headers or {}), "X-Apple-Client-Name": self._name}
        return await self._http.post(path, headers=headers, **kwargs)


def install(name: str) -> None:
    def pair_setup(auth_type: Any, connection: Any) -> Any:
        return _pair_setup(auth_type, NamedConnection(connection, name))

    pairing.pair_setup = pair_setup

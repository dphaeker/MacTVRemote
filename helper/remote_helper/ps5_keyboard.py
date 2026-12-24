"""Typing into the PS5's on-screen keyboard over a Remote Play session.

playdirector's engine names the keyboard messages but doesn't handle them, so
this adds them to its session. The message layouts follow chiaki-ng's
lib/src/ctrl.c.
"""

from __future__ import annotations

import logging
import struct
from typing import Any, Callable

from pyremoteplay import RPDevice
from pyremoteplay.session import Session

_LOGGER = logging.getLogger(__name__)

HEADER = struct.Struct("!IHxx")  # payload size, message type
MESSAGE = Session.MessageType
KEYBOARD_ENABLE = 0x0D
ENABLE_SIGNATURE = bytes.fromhex("00000001000005ae0000000000000000")
OPEN_HEADER = struct.Struct("!28xI")  # text length, then the text
CHANGE_HEADER = struct.Struct("!II8x16xI")  # counter, text length, text length
ACCEPT = bytes(4)

# Called with the field's text when the keyboard opens and None when it closes.
Listener = Callable[["str | None"], None]


class SessionKeyboard:
    """Adds keyboard messages to one session."""

    def __init__(self, session: Any, listener: Listener) -> None:
        self.is_open = False
        self._session = session
        self._listener = listener
        self._buffer = b""
        self._counter = 0
        self._handle_message = session._handle
        # The console counts only messages that have a payload, and expects the
        # payload to be encrypted. The engine gets both wrong, which is harmless
        # for buttons (they use another channel) but garbles text.
        session._handle = self._receive
        session._build_msg = self._build
        session._send_hb_response = self._heartbeat

    def enable(self) -> None:
        self._send(KEYBOARD_ENABLE, ENABLE_SIGNATURE)
        self._send(MESSAGE.KEYBOARD_ENABLE_TOGGLE, b"\x01")

    def set_text(self, text: str) -> None:
        """Replace everything in the field."""
        data = text.encode()
        self._counter += 1
        self._send(
            MESSAGE.KEYBOARD_TEXT_CHANGE_REQ,
            CHANGE_HEADER.pack(self._counter, len(data), len(data)) + data,
        )

    def accept(self) -> None:
        """Press the keyboard's Done button."""
        self._send(MESSAGE.KEYBOARD_CLOSE_REQ, ACCEPT)
        self._closed()

    def _send(self, message: int, payload: bytes = b"") -> None:
        self._session._send(self._build(message, payload))

    def _build(self, message: int, payload: bytes = b"") -> bytes:
        if payload:
            payload = self._session._cipher.encrypt(payload)
        return HEADER.pack(len(payload), message) + payload

    def _heartbeat(self) -> None:
        self._send(MESSAGE.HEARTBEAT_RESPONSE)

    def _receive(self, data: bytes) -> None:
        """Split the stream into messages; the engine expects one at a time."""
        self._buffer += data
        while len(self._buffer) >= HEADER.size:
            size, message = HEADER.unpack_from(self._buffer)
            end = HEADER.size + size
            if len(self._buffer) < end:
                return
            frame, self._buffer = self._buffer[:end], self._buffer[end:]
            if message == MESSAGE.KEYBOARD_OPEN:
                self._opened(self._decrypt(frame))
            elif message == MESSAGE.KEYBOARD_CLOSE_REMOTE:
                self._decrypt(frame)
                self._closed()
            else:
                self._handle_message(frame)

    def _decrypt(self, frame: bytes) -> bytes:
        payload = frame[HEADER.size :]
        return self._session._cipher.decrypt(payload) if payload else b""

    def _opened(self, payload: bytes) -> None:
        text = ""
        if len(payload) >= OPEN_HEADER.size:
            (length,) = OPEN_HEADER.unpack_from(payload)
            text = payload[OPEN_HEADER.size :][:length].decode(errors="replace")
        self.is_open = True
        self._listener(text)

    def _closed(self) -> None:
        if self.is_open:
            self.is_open = False
            self._listener(None)


class KeyboardDevice(RPDevice):
    """A console whose sessions can type."""

    def __init__(self, host: str, listener: Listener) -> None:
        super().__init__(host, fetch_media=False)
        self.keyboard: SessionKeyboard | None = None
        self.keyboard_wanted = True
        self._listener = listener

    def create_session(self, *args: Any, **kwargs: Any) -> Any:
        session = super().create_session(*args, **kwargs)
        self.keyboard = None
        if session and self.keyboard_wanted:
            self.keyboard = SessionKeyboard(session, self._listener)
        return session

    async def connect(self) -> bool:
        connected = await super().connect()
        if connected and self.keyboard:
            self.keyboard.enable()
        return connected

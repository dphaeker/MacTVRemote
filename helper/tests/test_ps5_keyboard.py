"""Keyboard messages, checked against the console's side of the encryption."""

import struct

from pyremoteplay.crypt import SessionCipher
import pytest

from remote_helper.ps5_keyboard import SessionKeyboard

KEY, NONCE = bytes(range(16)), bytes(range(16, 32))


def cipher():
    return SessionCipher("PS5", KEY, NONCE, counter=5)


class EngineSession:
    """The parts of pyremoteplay's session that the keyboard touches."""

    def __init__(self):
        self._cipher = cipher()
        self.sent = b""
        self.handled = []

    def _send(self, data):
        self.sent += data

    def _handle(self, frame):
        self.handled.append(frame)
        if frame[8:]:
            self._cipher.decrypt(frame[8:])


class Console:
    def __init__(self, session):
        self.session = session
        self.cipher = cipher()

    def frame(self, message, payload=b""):
        if payload:
            payload = self.cipher.encrypt(payload)
        return struct.pack("!IHH", len(payload), message, 0) + payload

    def received(self):
        messages = []
        while self.session.sent:
            size, message, _ = struct.unpack_from("!IHH", self.session.sent)
            payload = self.session.sent[8 : 8 + size]
            self.session.sent = self.session.sent[8 + size :]
            messages.append((message, self.cipher.decrypt(payload) if payload else b""))
        return messages


@pytest.fixture
def parts():
    session = EngineSession()
    changes = []
    keyboard = SessionKeyboard(session, changes.append)
    return session, keyboard, Console(session), changes


def opened(text):
    return bytes(28) + struct.pack("!I", len(text.encode())) + text.encode()


def test_text_stays_readable_after_heartbeats(parts):
    session, keyboard, console, _ = parts
    keyboard.enable()
    session._send_hb_response()
    session._send(session._build_msg(0xFE))
    keyboard.set_text("héllo")
    keyboard.accept()
    messages = console.received()
    assert [message for message, _ in messages] == [0x0D, 0x20, 0x1FE, 0xFE, 0x23, 0x25]
    assert messages[1][1] == b"\x01"
    text = messages[4][1]
    counter, length = struct.unpack_from("!II", text)
    assert (counter, length) == (1, 6)
    assert struct.unpack_from("!I", text, 32) == (6,)
    assert text[36:].decode() == "héllo"
    assert messages[5][1] == bytes(4)


def test_open_and_close_arriving_in_pieces_and_together(parts):
    session, keyboard, console, changes = parts
    stream = (
        console.frame(0x33, b"session id")
        + console.frame(0x21, opened("Dave's"))
        + console.frame(0xFE)
        + console.frame(0x22, bytes(4))
        + console.frame(0x21, opened(""))
    )
    for start in range(0, len(stream), 7):
        session._handle(stream[start : start + 7])
    assert changes == ["Dave's", None, ""]
    assert keyboard.is_open
    # Everything else still reaches the engine, one message at a time.
    assert [frame[5] for frame in session.handled] == [0x33, 0xFE]

"""Entry point: ``python -m remote_helper --data-dir <folder>``."""

from __future__ import annotations

import argparse
import asyncio
import logging
import os
from pathlib import Path
import sys

from .server import Server
from .store import Store


async def _serve(data_dir: Path) -> None:
    # Keep the real stdout for replies and send stray prints to stderr, so a
    # library that prints can't corrupt the stream.
    output = os.fdopen(os.dup(sys.stdout.fileno()), "w", buffering=1)
    os.dup2(sys.stderr.fileno(), sys.stdout.fileno())

    def write(line: str) -> None:
        output.write(line)
        output.flush()

    server = Server(Store(data_dir / "devices.json"), write)
    reader = asyncio.StreamReader(limit=1024 * 1024)
    await asyncio.get_running_loop().connect_read_pipe(
        lambda: asyncio.StreamReaderProtocol(reader), sys.stdin
    )
    server.emit("ready", {})
    # stdin closes when the app quits or crashes, which ends this process too.
    while line := await reader.readline():
        server.receive(line.decode())
    await asyncio.wait_for(server.close(), 5)


def main() -> None:
    parser = argparse.ArgumentParser(prog="remote_helper")
    parser.add_argument("--data-dir", type=Path, required=True)
    parser.add_argument("--verbose", action="store_true")
    arguments = parser.parse_args()
    # Library debug logs include pairing keys, so stay above that level.
    logging.basicConfig(
        stream=sys.stderr,
        level=logging.INFO if arguments.verbose else logging.WARNING,
        format="%(levelname)s %(name)s: %(message)s",
    )
    asyncio.run(_serve(arguments.data_dir))


if __name__ == "__main__":
    main()

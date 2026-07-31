"""Process entry point for the Nippy IPython helper."""

from __future__ import annotations

import asyncio
import os
import signal
import sys
from types import FrameType
from typing import BinaryIO

from .protocol import MAX_LINE_BYTES, ProtocolError, decode_line, encode_line
from .shell import ExecutionCore

_PROTOCOL_FD = 3


def _read_record(stream: BinaryIO) -> bytes | None:
    line = stream.readline(MAX_LINE_BYTES + 2)
    if not line:
        return None
    if not line.endswith(b"\n"):
        if len(line) > MAX_LINE_BYTES:
            raise ProtocolError("protocol line exceeds maximum size")
        raise ProtocolError("protocol request is missing its newline")
    return line[:-1]


async def _serve(requests: BinaryIO, responses: BinaryIO) -> None:
    core = ExecutionCore(responses.write)
    while True:
        record = _read_record(requests)
        if record is None:
            return
        request = decode_line(record)
        request_id = request["request_id"]

        def started(request_id: object = request_id) -> None:
            responses.write(
                encode_line(
                    {
                        "protocol": 1,
                        "request_id": request_id,
                        "event": "started",
                    }
                )
            )

        await core.handle(request, started)


def _raise_keyboard_interrupt(
    signum: int,
    frame: FrameType | None,
) -> None:
    del signum, frame
    raise KeyboardInterrupt


def main() -> int:
    """Read requests from stdin and write events to file descriptor 3."""
    try:
        responses = os.fdopen(_PROTOCOL_FD, "wb", buffering=0)
    except OSError as error:
        message = f"nippy helper: cannot open protocol pipe: {error}"
        print(message, file=sys.stderr)
        return 2

    previous_sigint = signal.signal(
        signal.SIGINT,
        _raise_keyboard_interrupt,
    )
    try:
        try:
            with responses:
                asyncio.run(_serve(sys.stdin.buffer, responses))
        except (BrokenPipeError, ConnectionError):
            return 0
        except ProtocolError as error:
            print(f"nippy helper: invalid request: {error}", file=sys.stderr)
            return 2
        except BaseException as error:
            print(f"nippy helper: fatal error: {error}", file=sys.stderr)
            return 1
        return 0
    finally:
        signal.signal(signal.SIGINT, previous_sigint)


if __name__ == "__main__":
    raise SystemExit(main())

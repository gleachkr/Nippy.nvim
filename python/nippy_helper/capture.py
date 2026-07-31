"""Ordered output capture for embedded IPython execution."""

from __future__ import annotations

import io
import sys
from collections.abc import Callable, Iterator, Mapping
from contextlib import contextmanager
from typing import BinaryIO, TextIO, cast

from .protocol import ProtocolError, encode_line

WriteBytes = Callable[[bytes], object]
_TRUNCATION_MARKER = "\n… truncated to protocol record limit"


def _truncate_utf8(text: str, maximum: int) -> str:
    encoded = text.encode("utf-8")
    if len(encoded) <= maximum:
        return text
    marker = _TRUNCATION_MARKER.encode("utf-8")
    prefix = encoded[: maximum - len(marker)]
    return prefix.decode("utf-8", errors="ignore") + _TRUNCATION_MARKER


class ProtocolWriter:
    """Validate and encode messages before writing protocol bytes."""

    def __init__(self, write: WriteBytes) -> None:
        self._write = write

    def send(self, message: Mapping[str, object]) -> None:
        self._write(encode_line(message))


class EventEmitter:
    """Build ordered, bounded events for one execution request."""

    def __init__(self, request_id: int, writer: ProtocolWriter) -> None:
        self.request_id = request_id
        self.writer = writer
        self.sequence = 0
        self._pending_name: str | None = None
        self._pending_parts: list[str] = []
        self._pending_bytes = 0

    def stream(self, name: str, text: str) -> None:
        if not text:
            return
        if self._pending_name is not None and self._pending_name != name:
            self.flush()
        self._pending_name = name
        self._pending_parts.append(text)
        self._pending_bytes += len(text.encode("utf-8"))
        if "\n" in text or self._pending_bytes >= 64 * 1024:
            self.flush()

    def flush_stream(self, name: str) -> None:
        if self._pending_name == name:
            self.flush()

    def flush(self) -> None:
        if self._pending_name is None:
            return
        name = self._pending_name
        text = "".join(self._pending_parts)
        self._pending_name = None
        self._pending_parts = []
        self._pending_bytes = 0
        self._send_stream_chunks(name, text)

    def display(
        self,
        data: Mapping[str, object],
        metadata: Mapping[str, object] | None = None,
        display_id: str | None = None,
        *,
        update: bool = False,
    ) -> None:
        self.flush()
        message: dict[str, object] = {
            **self._event("display"),
            "display_id": display_id,
            "data": dict(data),
            "metadata": dict(metadata or {}),
        }
        if update:
            message["update"] = True
        try:
            self.writer.send(message)
        except ProtocolError:
            plain = data.get("text/plain", "display output omitted")
            message["data"] = {
                "text/plain": _truncate_utf8(str(plain), 512 * 1024)
            }
            message["metadata"] = {}
            self.writer.send(message)

    def error(
        self,
        exception_type: str,
        message: str,
        frames: list[dict[str, object]],
        traceback_text: str,
    ) -> None:
        self.flush()
        event = self._event("error")
        error_message: dict[str, object] = {
            **event,
            "status": "error",
            "exception_type": exception_type,
            "message": message,
            "frames": frames,
            "traceback_text": traceback_text,
        }
        try:
            self.writer.send(error_message)
        except ProtocolError:
            error_message.update(
                {
                    "exception_type": _truncate_utf8(
                        exception_type,
                        4 * 1024,
                    ),
                    "message": _truncate_utf8(message, 128 * 1024),
                    "frames": self._bounded_frames(frames),
                    "traceback_text": _truncate_utf8(
                        traceback_text,
                        512 * 1024,
                    ),
                }
            )
            self.writer.send(error_message)

    def complete(self, status: str, execution_count: int | None) -> None:
        self.flush()
        self.writer.send(
            {
                "protocol": 1,
                "request_id": self.request_id,
                "event": "complete",
                "status": status,
                "execution_count": execution_count,
            }
        )

    def _event(self, event: str) -> dict[str, object]:
        self.sequence += 1
        return {
            "protocol": 1,
            "request_id": self.request_id,
            "event": event,
            "sequence": self.sequence,
        }

    def _bounded_frames(
        self,
        frames: list[dict[str, object]],
    ) -> list[dict[str, object]]:
        bounded = []
        for frame in frames[:32]:
            bounded.append(
                {
                    "filename": _truncate_utf8(
                        str(frame["filename"]),
                        4 * 1024,
                    ),
                    "line": frame["line"],
                    "column": frame["column"],
                    "cell": bool(frame.get("cell", False)),
                    "function": _truncate_utf8(
                        str(frame["function"]),
                        4 * 1024,
                    ),
                    "source": _truncate_utf8(
                        str(frame["source"]),
                        4 * 1024,
                    ),
                }
            )
        return bounded

    def _send_stream_chunks(self, name: str, text: str) -> None:
        remaining = text
        while remaining:
            event = self._event("stream")
            size = self._largest_stream_prefix(event, name, remaining)
            if size == 0:
                raise ProtocolError("stream event cannot fit protocol limit")
            self.writer.send(
                {
                    **event,
                    "name": name,
                    "text": remaining[:size],
                }
            )
            remaining = remaining[size:]

    def _largest_stream_prefix(
        self,
        event: Mapping[str, object],
        name: str,
        text: str,
    ) -> int:
        low = 1
        high = len(text)
        result = 0
        while low <= high:
            middle = (low + high) // 2
            message = {
                **event,
                "name": name,
                "text": text[:middle],
            }
            try:
                encode_line(message)
            except ProtocolError:
                high = middle - 1
            else:
                result = middle
                low = middle + 1
        return result


class _BinaryCapture:
    def __init__(self, name: str, emitter: EventEmitter) -> None:
        self._name = name
        self._emitter = emitter

    def writable(self) -> bool:
        return True

    def write(self, data: bytes | bytearray) -> int:
        value = bytes(data)
        self._emitter.stream(
            self._name,
            value.decode("utf-8", errors="replace"),
        )
        return len(value)

    def flush(self) -> None:
        self._emitter.flush_stream(self._name)


class CaptureStream:
    """A text stream that turns writes into ordered stream events."""

    def __init__(self, name: str, emitter: EventEmitter) -> None:
        self._name = name
        self._emitter = emitter
        self._buffer = _BinaryCapture(name, emitter)

    @property
    def encoding(self) -> str:
        return "utf-8"

    @property
    def errors(self) -> str:
        return "replace"

    @property
    def buffer(self) -> BinaryIO:
        return cast(BinaryIO, self._buffer)

    def writable(self) -> bool:
        return True

    def isatty(self) -> bool:
        return False

    def write(self, text: str) -> int:
        if not isinstance(text, str):
            raise TypeError("write() argument must be str")
        self._emitter.stream(self._name, text)
        return len(text)

    def flush(self) -> None:
        self._emitter.flush_stream(self._name)

    def fileno(self) -> int:
        raise io.UnsupportedOperation(
            "captured stream has no file descriptor"
        )


@contextmanager
def capture_stdio(emitter: EventEmitter) -> Iterator[None]:
    """Temporarily capture Python-level stdout and stderr writes."""
    stdout = CaptureStream("stdout", emitter)
    stderr = CaptureStream("stderr", emitter)
    previous_stdout = sys.stdout
    previous_stderr = sys.stderr
    sys.stdout = cast(TextIO, stdout)
    sys.stderr = cast(TextIO, stderr)
    try:
        yield
    finally:
        emitter.flush()
        sys.stdout = previous_stdout
        sys.stderr = previous_stderr

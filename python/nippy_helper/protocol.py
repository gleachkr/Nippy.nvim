"""Validation and framing for version 1 of the Nippy helper protocol."""

from __future__ import annotations

import json
from collections.abc import Mapping
from typing import TypeGuard, TypeVar, cast

VERSION = 1
MAX_LINE_BYTES = 1024 * 1024
MAX_REQUEST_ID = 9_007_199_254_740_991

Message = Mapping[str, object]
T = TypeVar("T")
_MISSING = object()


class ProtocolError(ValueError):
    """A malformed or unsupported protocol message."""


def _is_integer(value: object) -> TypeGuard[int]:
    return isinstance(value, int) and not isinstance(value, bool)


def _require_type(
    message: Message,
    field: str,
    expected: type[T],
) -> T:
    value = message.get(field)
    if not isinstance(value, expected):
        name = expected.__name__
        raise ProtocolError(f"{field} must be a {name}")
    return value


def _require_integer(
    message: Message,
    field: str,
    minimum: int,
    maximum: int | None = None,
) -> int:
    value = message.get(field)
    if not _is_integer(value):
        raise ProtocolError(f"{field} must be an integer")
    if value < minimum or maximum is not None and value > maximum:
        raise ProtocolError(f"{field} is outside the supported range")
    return value


def _require_nonempty_string(message: Message, field: str) -> str:
    value = _require_type(message, field, str)
    if not value:
        raise ProtocolError(f"{field} must not be empty")
    return value


def _validate_rendering_hints(message: Message) -> None:
    for field in ("display_width", "display_height"):
        if field in message:
            _require_integer(message, field, 1, 10_000)
    if "formatters" in message:
        _require_type(message, "formatters", dict)


def _validate_execute(message: Message) -> None:
    _require_nonempty_string(message, "cell_id")
    _require_type(message, "code", str)
    _require_nonempty_string(message, "filename")
    _require_integer(message, "start_line", 1)
    _require_type(message, "store_history", bool)
    _validate_rendering_hints(message)


def _validate_inspect(message: Message) -> None:
    _require_nonempty_string(message, "expression")
    _validate_rendering_hints(message)


def _validate_summary(message: Message) -> None:
    _validate_inspect(message)


def _validate_sequence(message: Message) -> None:
    _require_integer(message, "sequence", 1)


def _validate_stream(message: Message) -> None:
    _validate_sequence(message)
    if message.get("name") not in {"stdout", "stderr"}:
        raise ProtocolError("name must be stdout or stderr")
    _require_type(message, "text", str)


def _validate_display(message: Message) -> None:
    _validate_sequence(message)
    _require_type(message, "data", dict)
    _require_type(message, "metadata", dict)
    display_id = message.get("display_id", _MISSING)
    if (
        display_id is _MISSING
        or display_id is not None
        and not isinstance(
            display_id,
            str,
        )
    ):
        raise ProtocolError("display_id must be a string or null")


def _validate_frame(frame: object) -> None:
    if not isinstance(frame, dict):
        raise ProtocolError("each frame must be an object")
    _require_nonempty_string(frame, "filename")
    _require_integer(frame, "line", 1)

    column = frame.get("column", _MISSING)
    if column is _MISSING:
        raise ProtocolError("column must be an integer or null")
    if column is not None:
        _require_integer(frame, "column", 1)

    if "cell" in frame:
        _require_type(frame, "cell", bool)
    _require_type(frame, "function", str)
    _require_type(frame, "source", str)


def _validate_error(message: Message) -> None:
    _validate_sequence(message)
    if message.get("status") != "error":
        raise ProtocolError("error status must be error")
    for field in ("exception_type", "message", "traceback_text"):
        _require_type(message, field, str)

    frames = _require_type(message, "frames", list)
    for frame in frames:
        _validate_frame(frame)


def _validate_started(message: Message) -> None:
    del message


def _validate_complete(message: Message) -> None:
    if message.get("status") not in {"ok", "error", "interrupted"}:
        raise ProtocolError("complete status is invalid")

    count = message.get("execution_count", _MISSING)
    if count is _MISSING:
        raise ProtocolError(
            "execution_count must be a non-negative integer or null"
        )
    if count is not None:
        _require_integer(message, "execution_count", 0)


_REQUEST_VALIDATORS = {
    "execute": _validate_execute,
    "inspect": _validate_inspect,
    "summary": _validate_summary,
}
_EVENT_VALIDATORS = {
    "complete": _validate_complete,
    "display": _validate_display,
    "error": _validate_error,
    "started": _validate_started,
    "stream": _validate_stream,
}


def validate_message(message: object) -> None:
    """Validate one decoded protocol message or raise ProtocolError."""
    if not isinstance(message, Mapping):
        raise ProtocolError("message must be an object")
    version = message.get("protocol")
    if not _is_integer(version) or version != VERSION:
        raise ProtocolError("unsupported protocol version")
    _require_integer(message, "request_id", 1, MAX_REQUEST_ID)

    has_op = "op" in message
    has_event = "event" in message
    if has_op == has_event:
        raise ProtocolError("message must contain exactly one of op or event")

    if has_op:
        operation = _require_type(message, "op", str)
        validator = _REQUEST_VALIDATORS.get(operation)
        unknown = "unknown operation"
    else:
        event = _require_type(message, "event", str)
        validator = _EVENT_VALIDATORS.get(event)
        unknown = "unknown event"
    if validator is None:
        raise ProtocolError(unknown)

    validator(message)


def decode_line(line: object) -> dict[str, object]:
    """Decode one newline-free UTF-8 protocol record."""
    if not isinstance(line, bytes):
        raise ProtocolError("protocol line must be bytes")
    if not line:
        raise ProtocolError("protocol line must not be empty")
    if len(line) > MAX_LINE_BYTES:
        raise ProtocolError("protocol line exceeds maximum size")
    if b"\n" in line or b"\r" in line:
        raise ProtocolError("protocol line contains an unescaped newline")

    try:
        message: object = json.loads(line)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ProtocolError(
            f"protocol line is not valid JSON: {error}"
        ) from error

    validate_message(message)
    return cast(dict[str, object], message)


def encode_line(message: Message) -> bytes:
    """Validate and encode one message with its newline delimiter."""
    validate_message(message)
    try:
        encoded = json.dumps(
            message,
            ensure_ascii=False,
            separators=(",", ":"),
        ).encode()
    except (TypeError, ValueError) as error:
        raise ProtocolError(
            f"protocol message is not JSON serializable: {error}"
        ) from error
    if len(encoded) > MAX_LINE_BYTES:
        raise ProtocolError("protocol message exceeds maximum size")
    return encoded + b"\n"

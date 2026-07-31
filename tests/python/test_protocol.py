import json
from pathlib import Path

import pytest

from nippy_helper.protocol import (
    MAX_LINE_BYTES,
    ProtocolError,
    decode_line,
    encode_line,
    validate_message,
)

FIXTURES = Path(__file__).parents[1] / "fixtures" / "protocol"
FIXTURE_NAMES = (
    "success",
    "stream",
    "display",
    "error",
    "completion",
)


def load_fixture(name: str) -> dict[str, object]:
    content = (FIXTURES / f"{name}.json").read_text()
    value = json.loads(content)
    assert isinstance(value, dict)
    return value


@pytest.mark.parametrize("name", FIXTURE_NAMES)
def test_shared_protocol_fixtures_are_valid(name: str) -> None:
    validate_message(load_fixture(name))


@pytest.mark.parametrize("name", FIXTURE_NAMES)
def test_shared_protocol_fixtures_round_trip(name: str) -> None:
    message = load_fixture(name)
    line = encode_line(message)

    assert line.endswith(b"\n")
    assert b"\n" not in line[:-1]
    assert decode_line(line[:-1]) == message


@pytest.mark.parametrize(
    ("change", "match"),
    [
        ({"protocol": 2}, "unsupported protocol"),
        ({"request_id": 0}, "outside the supported range"),
        ({"op": "unknown"}, "unknown operation"),
        ({"event": "stream", "op": "execute"}, "exactly one"),
    ],
)
def test_invalid_execute_messages_are_rejected(
    change: dict[str, object],
    match: str,
) -> None:
    message = load_fixture("success")
    message.update(change)

    with pytest.raises(ProtocolError, match=match):
        validate_message(message)


def test_frame_cell_marker_must_be_boolean() -> None:
    message = load_fixture("error")
    frames = message["frames"]
    assert isinstance(frames, list)
    assert isinstance(frames[0], dict)
    frames[0]["cell"] = "yes"

    with pytest.raises(ProtocolError, match="cell must be a bool"):
        validate_message(message)


def test_started_event_is_valid_without_an_output_sequence() -> None:
    validate_message(
        {
            "protocol": 1,
            "request_id": 7,
            "event": "started",
        }
    )


def test_inspect_summary_and_rendering_hints_are_valid() -> None:
    for operation in ("inspect", "summary"):
        validate_message(
            {
                "protocol": 1,
                "request_id": 8,
                "op": operation,
                "expression": "model.layer",
                "display_width": 100,
                "display_height": 20,
                "formatters": {"pandas": "auto"},
            }
        )


def test_invalid_rendering_hints_are_rejected() -> None:
    message = load_fixture("success")
    message["display_width"] = 0
    with pytest.raises(ProtocolError, match="outside the supported range"):
        validate_message(message)

    message = load_fixture("success")
    message["formatters"] = "auto"
    with pytest.raises(ProtocolError, match="formatters must be a dict"):
        validate_message(message)


def test_boolean_request_id_is_not_an_integer() -> None:
    message = load_fixture("success")
    message["request_id"] = True

    with pytest.raises(ProtocolError, match="must be an integer"):
        validate_message(message)


def test_decode_rejects_newlines_and_oversized_records() -> None:
    with pytest.raises(ProtocolError, match="unescaped newline"):
        decode_line(b"{}\n")

    oversized = b" " * (MAX_LINE_BYTES + 1)
    with pytest.raises(ProtocolError, match="exceeds maximum size"):
        decode_line(oversized)


def test_encode_rejects_oversized_messages() -> None:
    message = load_fixture("success")
    message["code"] = "x" * MAX_LINE_BYTES

    with pytest.raises(ProtocolError, match="exceeds maximum size"):
        encode_line(message)

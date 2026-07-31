from __future__ import annotations

from collections.abc import Mapping

import pytest

from nippy_helper.protocol import MAX_LINE_BYTES, decode_line
from nippy_helper.shell import ExecutionCore


def request(
    request_id: int,
    code: str,
    *,
    store_history: bool = True,
) -> dict[str, object]:
    return {
        "protocol": 1,
        "request_id": request_id,
        "op": "execute",
        "cell_id": f"cell-{request_id}",
        "code": code,
        "filename": "/tmp/notebook.py",
        "start_line": 1,
        "store_history": store_history,
    }


class Records:
    def __init__(self) -> None:
        self.lines: list[bytes] = []

    def write(self, line: bytes) -> None:
        self.lines.append(line)

    def messages(self) -> list[dict[str, object]]:
        return [decode_line(line[:-1]) for line in self.lines]


async def execute(
    core: ExecutionCore,
    records: Records,
    value: Mapping[str, object],
) -> list[dict[str, object]]:
    start = len(records.lines)
    await core.execute(value)
    return [decode_line(line[:-1]) for line in records.lines[start:]]


async def handle(
    core: ExecutionCore,
    records: Records,
    value: Mapping[str, object],
) -> list[dict[str, object]]:
    start = len(records.lines)
    await core.handle(value)
    return [decode_line(line[:-1]) for line in records.lines[start:]]


def action_request(
    request_id: int,
    operation: str,
    expression: str,
) -> dict[str, object]:
    return {
        "protocol": 1,
        "request_id": request_id,
        "op": operation,
        "expression": expression,
        "display_width": 100,
        "display_height": 20,
        "formatters": {},
    }


@pytest.mark.asyncio
async def test_interrupt_at_started_boundary_is_handled() -> None:
    records = Records()
    core = ExecutionCore(records.write)

    def interrupt() -> None:
        raise KeyboardInterrupt

    await core.execute(request(12, "40 + 2"), interrupt)

    assert records.messages() == [
        {
            "protocol": 1,
            "request_id": 12,
            "event": "complete",
            "status": "interrupted",
            "execution_count": 1,
        }
    ]


@pytest.mark.asyncio
async def test_namespace_and_execution_count_persist() -> None:
    records = Records()
    core = ExecutionCore(records.write)

    first = await execute(core, records, request(1, "answer = 6 * 7"))
    second = await execute(core, records, request(2, "answer"))

    assert first == [
        {
            "protocol": 1,
            "request_id": 1,
            "event": "complete",
            "status": "ok",
            "execution_count": 1,
        }
    ]
    assert second[0]["event"] == "display"
    assert second[0]["data"] == {"text/plain": "42"}
    assert second[1]["event"] == "complete"
    assert second[1]["execution_count"] == 2


@pytest.mark.asyncio
async def test_stdout_stderr_and_displays_retain_order() -> None:
    records = Records()
    core = ExecutionCore(records.write)
    code = """\
import sys
from IPython.display import display
print("one")
sys.stderr.write("warning\\n")
display("middle")
print("two")
"done"
"""

    messages = await execute(core, records, request(3, code))

    assert [message["event"] for message in messages] == [
        "stream",
        "stream",
        "display",
        "stream",
        "display",
        "complete",
    ]
    assert [message.get("sequence") for message in messages] == [
        1,
        2,
        3,
        4,
        5,
        None,
    ]
    assert messages[0]["name"] == "stdout"
    assert messages[0]["text"] == "one\n"
    assert messages[1]["name"] == "stderr"
    assert messages[1]["text"] == "warning\n"
    assert messages[2]["data"] == {"text/plain": "'middle'"}
    assert messages[3]["text"] == "two\n"
    assert messages[4]["data"] == {"text/plain": "'done'"}


@pytest.mark.asyncio
async def test_display_bundles_keep_metadata_and_display_ids() -> None:
    records = Records()
    core = ExecutionCore(records.write)
    code = """\
from IPython.display import display
display(
    {"text/plain": "plain", "text/html": "<b>plain</b>"},
    raw=True,
    metadata={"text/plain": {"expanded": True}},
    display_id="result-1",
)
"""

    messages = await execute(core, records, request(4, code))

    assert messages[0]["event"] == "display"
    assert messages[0]["display_id"] == "result-1"
    assert messages[0]["data"] == {
        "text/plain": "plain",
        "text/html": "<b>plain</b>",
    }
    assert messages[0]["metadata"] == {"text/plain": {"expanded": True}}
    assert messages[-1]["status"] == "ok"


@pytest.mark.asyncio
async def test_magics_and_top_level_await_work() -> None:
    records = Records()
    core = ExecutionCore(records.write)

    magic = await execute(core, records, request(4, "%pwd"))
    awaited = await execute(
        core,
        records,
        request(
            5,
            "import asyncio\nawait asyncio.sleep(0)\n21 * 2",
        ),
    )

    assert magic[-1]["status"] == "ok"
    assert magic[0]["event"] == "display"
    assert awaited[0]["data"] == {"text/plain": "42"}
    assert awaited[-1]["status"] == "ok"


@pytest.mark.asyncio
@pytest.mark.parametrize(
    ("code", "exception_type", "line", "column"),
    [
        ("value = 1\nvalue / 0", "ZeroDivisionError", 2, 1),
        ("value =", "SyntaxError", 1, 8),
    ],
)
async def test_errors_are_structured(
    code: str,
    exception_type: str,
    line: int,
    column: int,
) -> None:
    records = Records()
    core = ExecutionCore(records.write)

    messages = await execute(core, records, request(6, code))

    assert [message["event"] for message in messages] == [
        "error",
        "complete",
    ]
    error = messages[0]
    assert error["status"] == "error"
    assert error["exception_type"] == exception_type
    frames = error["frames"]
    assert isinstance(frames, list)
    assert frames[0]["filename"] == "/tmp/notebook.py"
    assert frames[0]["cell"] is True
    assert frames[0]["line"] == line
    assert frames[0]["column"] == column
    traceback_text = error["traceback_text"]
    assert isinstance(traceback_text, str)
    assert "Traceback (most recent call last)" in traceback_text
    assert messages[1]["status"] == "error"


@pytest.mark.asyncio
async def test_prior_input_frames_are_not_marked_as_current_cell() -> None:
    records = Records()
    core = ExecutionCore(records.write)
    await execute(
        core,
        records,
        request(20, "def fail():\n    return 1 / 0"),
    )

    messages = await execute(core, records, request(21, "fail()"))
    frames = messages[0]["frames"]

    assert isinstance(frames, list)
    assert frames[0]["cell"] is True
    assert frames[0]["filename"] == "/tmp/notebook.py"
    assert frames[1]["cell"] is False
    assert str(frames[1]["filename"]).startswith("<ipython-input-")


@pytest.mark.asyncio
async def test_input_raises_a_clear_error_and_shell_remains_usable() -> None:
    records = Records()
    core = ExecutionCore(records.write)

    failed = await execute(core, records, request(7, 'input("name: ")'))
    recovered = await execute(core, records, request(8, "40 + 2"))

    assert failed[0]["exception_type"] == "NippyInputUnsupported"
    message = failed[0]["message"]
    assert isinstance(message, str)
    assert "stdin for requests" in message
    assert failed[-1]["status"] == "error"
    assert recovered[0]["data"] == {"text/plain": "42"}
    assert recovered[-1]["status"] == "ok"


@pytest.mark.asyncio
async def test_safe_inspection_uses_the_persistent_namespace() -> None:
    records = Records()
    core = ExecutionCore(records.write)
    await execute(
        core,
        records,
        request(30, "import types\nroot = types.SimpleNamespace(value=42)"),
    )

    messages = await handle(
        core,
        records,
        action_request(31, "inspect", "root.value"),
    )

    assert messages[0]["event"] == "display"
    assert messages[0]["data"] == {
        "text/plain": "root.value\ntype: int\nvalue: 42"
    }
    assert messages[1]["event"] == "complete"
    assert messages[1]["execution_count"] is None
    assert messages[1]["status"] == "ok"


@pytest.mark.asyncio
async def test_rejected_inspection_does_not_terminate_the_session() -> None:
    records = Records()
    core = ExecutionCore(records.write)

    rejected = await handle(
        core,
        records,
        action_request(32, "inspect", "len([1])"),
    )
    recovered = await execute(core, records, request(33, "40 + 2"))

    assert rejected[0]["event"] == "error"
    assert "only an identifier" in str(rejected[0]["message"])
    assert rejected[-1]["status"] == "error"
    assert recovered[0]["data"] == {"text/plain": "42"}
    assert recovered[-1]["status"] == "ok"


@pytest.mark.asyncio
async def test_native_output_cannot_corrupt_protocol(
    capfd: pytest.CaptureFixture[str],
) -> None:
    records = Records()
    core = ExecutionCore(records.write)
    code = """\
import os
os.write(1, b"native stdout\\n")
os.write(2, b"native stderr\\n")
print("captured")
"""

    messages = await execute(core, records, request(9, code))
    native = capfd.readouterr()

    assert native.out == "native stdout\n"
    assert native.err == "native stderr\n"
    assert messages[0]["event"] == "stream"
    assert messages[0]["text"] == "captured\n"
    assert all(line.endswith(b"\n") for line in records.lines)
    assert all(decode_line(line[:-1]) for line in records.lines)


@pytest.mark.asyncio
async def test_oversized_displays_fall_back_to_bounded_plain_text() -> None:
    records = Records()
    core = ExecutionCore(records.write)

    messages = await execute(
        core,
        records,
        request(10, f'"x" * {MAX_LINE_BYTES + 100_000}'),
    )

    assert messages[0]["event"] == "display"
    data = messages[0]["data"]
    assert isinstance(data, dict)
    plain = data["text/plain"]
    assert isinstance(plain, str)
    assert plain.endswith("truncated to protocol record limit")
    assert all(len(line) - 1 <= MAX_LINE_BYTES for line in records.lines)
    assert messages[-1]["status"] == "ok"


@pytest.mark.asyncio
async def test_oversized_errors_fall_back_to_bounded_records() -> None:
    records = Records()
    core = ExecutionCore(records.write)

    messages = await execute(
        core,
        records,
        request(
            11,
            f'raise ValueError("x" * {MAX_LINE_BYTES + 100_000})',
        ),
    )

    assert messages[0]["event"] == "error"
    message = messages[0]["message"]
    assert isinstance(message, str)
    assert message.endswith("truncated to protocol record limit")
    assert all(len(line) - 1 <= MAX_LINE_BYTES for line in records.lines)
    assert messages[-1]["status"] == "error"


@pytest.mark.asyncio
async def test_large_streams_are_split_into_bounded_records() -> None:
    records = Records()
    core = ExecutionCore(records.write)

    messages = await execute(
        core,
        records,
        request(10, f'print("x" * {MAX_LINE_BYTES + 100_000})'),
    )

    streams = [
        message for message in messages if message["event"] == "stream"
    ]
    assert len(streams) >= 2
    assert "".join(str(message["text"]) for message in streams) == (
        "x" * (MAX_LINE_BYTES + 100_000) + "\n"
    )
    assert all(len(line) - 1 <= MAX_LINE_BYTES for line in records.lines)
    assert messages[-1]["status"] == "ok"

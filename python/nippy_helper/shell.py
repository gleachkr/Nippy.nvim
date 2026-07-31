"""Persistent asynchronous IPython execution for Nippy."""

from __future__ import annotations

import asyncio
import builtins
import traceback
from collections.abc import Callable, Iterator, Mapping
from contextlib import contextmanager
from types import TracebackType
from typing import cast

from IPython.core.displayhook import DisplayHook
from IPython.core.displaypub import DisplayPublisher
from IPython.core.interactiveshell import ExecutionResult, InteractiveShell

from .capture import EventEmitter, ProtocolWriter, WriteBytes, capture_stdio
from .formatters import FormatterManager
from .inspect import (
    InspectionError,
    inspect_value,
    resolve_expression,
    torchinfo_summary,
)
from .protocol import ProtocolError, validate_message


class NippyInputUnsupported(RuntimeError):
    """Raised when executed code attempts to read interactive input."""


class _QuietInteractiveShell(InteractiveShell):
    """An InteractiveShell whose exceptions are emitted by Nippy."""

    def _showtraceback(
        self,
        etype: type[BaseException],
        evalue: BaseException,
        stb: list[str],
    ) -> None:
        del etype, evalue, stb

    def showsyntaxerror(
        self,
        filename: str | None = None,
        running_compiled_code: bool = False,
    ) -> None:
        del filename, running_compiled_code

    def showindentationerror(self) -> None:
        pass

    def show_usage_error(self, exc: BaseException) -> None:
        del exc


class _CaptureDisplayHook(DisplayHook):
    def __init__(
        self,
        shell: InteractiveShell,
        current_emitter: Callable[[], EventEmitter | None],
    ) -> None:
        super().__init__(shell=shell)
        self._current_emitter = current_emitter

    def write_output_prompt(self) -> None:
        pass

    def write_format_data(
        self,
        format_dict: dict[str, object],
        md_dict: dict[str, object] | None = None,
    ) -> None:
        emitter = self._current_emitter()
        if emitter is not None:
            emitter.display(format_dict, md_dict)


class _CaptureDisplayPublisher(DisplayPublisher):
    def __init__(
        self,
        shell: InteractiveShell,
        current_emitter: Callable[[], EventEmitter | None],
    ) -> None:
        super().__init__(shell=shell)
        self._current_emitter = current_emitter

    def publish(
        self,
        data: Mapping[str, object],
        metadata: Mapping[str, object] | None = None,
        source: object = None,
        *,
        transient: Mapping[str, object] | None = None,
        update: bool = False,
        **kwargs: object,
    ) -> None:
        del source, kwargs
        emitter = self._current_emitter()
        if emitter is None:
            return
        raw_display_id = (transient or {}).get("display_id")
        display_id = (
            raw_display_id if isinstance(raw_display_id, str) else None
        )
        emitter.display(
            data,
            metadata,
            display_id,
            update=update,
        )


def _unsupported_input(prompt: object = "") -> str:
    del prompt
    raise NippyInputUnsupported(
        "input() is unsupported because Nippy uses stdin for requests"
    )


@contextmanager
def _replace_input() -> Iterator[None]:
    previous = builtins.input
    builtins.input = _unsupported_input
    try:
        yield
    finally:
        builtins.input = previous


def _is_cell_filename(filename: str) -> bool:
    return filename.startswith("<ipython-input-")


def _source_line(code: str, line: int) -> str:
    lines = code.splitlines()
    if 1 <= line <= len(lines):
        return lines[line - 1]
    return ""


def _syntax_frame(
    error: SyntaxError,
    filename: str,
    code: str,
) -> dict[str, object]:
    line = error.lineno or 1
    return {
        "filename": filename,
        "line": line,
        "column": error.offset,
        "cell": True,
        "function": "<module>",
        "source": (error.text or _source_line(code, line)).rstrip("\n"),
    }


def _runtime_frames(
    error: BaseException,
    filename: str,
    code: str,
) -> list[dict[str, object]]:
    extracted = traceback.extract_tb(error.__traceback__)
    first_cell = next(
        (
            index
            for index, frame in enumerate(extracted)
            if _is_cell_filename(frame.filename)
        ),
        None,
    )
    current_cell_filename = (
        extracted[first_cell].filename if first_cell is not None else None
    )
    if first_cell is not None:
        extracted = extracted[first_cell:]

    frames: list[dict[str, object]] = []
    for frame in extracted:
        is_current_cell = frame.filename == current_cell_filename
        column = getattr(frame, "colno", None)
        line = frame.lineno or 1
        frames.append(
            {
                "filename": (filename if is_current_cell else frame.filename),
                "line": line,
                "column": column + 1 if column is not None else None,
                "cell": is_current_cell,
                "function": frame.name,
                "source": (
                    _source_line(code, line)
                    if is_current_cell
                    else frame.line or ""
                ),
            }
        )
    return frames


def _format_traceback(
    error: BaseException,
    frames: list[dict[str, object]],
) -> str:
    formatted = ["Traceback (most recent call last):\n"]
    summaries = [
        traceback.FrameSummary(
            cast(str, frame["filename"]),
            cast(int, frame["line"]),
            cast(str, frame["function"]),
            line=cast(str, frame["source"]),
        )
        for frame in frames
    ]
    formatted.extend(traceback.format_list(summaries))
    formatted.extend(traceback.format_exception_only(type(error), error))
    return "".join(formatted)


def _error_details(
    error: BaseException,
    filename: str,
    code: str,
) -> tuple[list[dict[str, object]], str]:
    if isinstance(error, SyntaxError):
        frames = [_syntax_frame(error, filename, code)]
    else:
        frames = _runtime_frames(error, filename, code)
    return frames, _format_traceback(error, frames)


class ExecutionCore:
    """Execute protocol requests in one persistent IPython namespace."""

    def __init__(self, write: WriteBytes) -> None:
        self.writer = ProtocolWriter(write)
        if _QuietInteractiveShell.initialized():
            _QuietInteractiveShell.clear_instance()
        self.shell = _QuietInteractiveShell.instance()
        self._emitter: EventEmitter | None = None
        self._lock = asyncio.Lock()

        def current() -> EventEmitter | None:
            return self._emitter

        self.shell.displayhook = _CaptureDisplayHook(self.shell, current)
        self.shell.display_trap.hook = self.shell.displayhook
        self.shell.display_pub = _CaptureDisplayPublisher(
            self.shell,
            current,
        )
        self.formatters = FormatterManager(self.shell)

    def _rendering_settings(
        self,
        request: Mapping[str, object],
    ) -> tuple[int, int, Mapping[str, object] | None]:
        width = request.get("display_width", 80)
        height = request.get("display_height", 20)
        options = request.get("formatters")
        return (
            cast(int, width),
            cast(int, height),
            cast(Mapping[str, object] | None, options),
        )

    async def handle(
        self,
        request: Mapping[str, object],
        on_started: Callable[[], object] | None = None,
    ) -> None:
        """Dispatch one validated protocol request."""
        validate_message(request)
        operation = request.get("op")
        if operation == "execute":
            await self.execute(request, on_started)
        elif operation == "inspect":
            await self._inspect(request, on_started, summary=False)
        elif operation == "summary":
            await self._inspect(request, on_started, summary=True)
        else:
            raise ProtocolError(
                "execution core received an unknown operation"
            )

    async def execute(
        self,
        request: Mapping[str, object],
        on_started: Callable[[], object] | None = None,
    ) -> None:
        """Validate and execute one version 1 execute request."""
        validate_message(request)
        if request.get("op") != "execute":
            raise ProtocolError(
                "execution core only accepts execute requests"
            )

        request_id = cast(int, request["request_id"])
        code = cast(str, request["code"])
        filename = cast(str, request["filename"])
        store_history = cast(bool, request["store_history"])
        width, height, formatter_options = self._rendering_settings(request)

        async with self._lock:
            emitter = EventEmitter(request_id, self.writer)
            self._emitter = emitter
            try:
                if on_started is not None:
                    on_started()
                with self.formatters.activate(
                    width,
                    height,
                    formatter_options,
                ):
                    result = await self._run_cell(
                        code,
                        store_history,
                        emitter,
                    )
            except KeyboardInterrupt:
                emitter.complete("interrupted", self.shell.execution_count)
            else:
                error = result.error_before_exec or result.error_in_exec
                if error is None:
                    emitter.complete("ok", result.execution_count)
                elif isinstance(error, KeyboardInterrupt):
                    emitter.complete("interrupted", result.execution_count)
                else:
                    frames, traceback_text = _error_details(
                        error,
                        filename,
                        code,
                    )
                    emitter.error(
                        type(error).__name__,
                        str(error),
                        frames,
                        traceback_text,
                    )
                    emitter.complete("error", result.execution_count)
            finally:
                self._emitter = None

    async def _inspect(
        self,
        request: Mapping[str, object],
        on_started: Callable[[], object] | None,
        *,
        summary: bool,
    ) -> None:
        request_id = cast(int, request["request_id"])
        expression = cast(str, request["expression"])
        width, height, formatter_options = self._rendering_settings(request)

        async with self._lock:
            emitter = EventEmitter(request_id, self.writer)
            self._emitter = emitter
            try:
                if on_started is not None:
                    on_started()
                with (
                    self.formatters.activate(
                        width,
                        height,
                        formatter_options,
                    ),
                    capture_stdio(emitter),
                    _replace_input(),
                ):
                    value = resolve_expression(
                        expression,
                        self.shell.user_ns,
                    )
                    if summary:
                        text = torchinfo_summary(value, width)
                    else:
                        text = inspect_value(
                            expression,
                            value,
                            self.formatters,
                        )
                emitter.display({"text/plain": text})
                emitter.complete("ok", None)
            except KeyboardInterrupt:
                emitter.complete("interrupted", None)
            except BaseException as error:
                if isinstance(error, InspectionError):
                    message = str(error)
                else:
                    message = f"inspection failed: {error}"
                emitter.error(
                    type(error).__name__,
                    message,
                    [],
                    f"{type(error).__name__}: {message}",
                )
                emitter.complete("error", None)
            finally:
                self._emitter = None

    async def _run_cell(
        self,
        code: str,
        store_history: bool,
        emitter: EventEmitter,
    ) -> ExecutionResult:
        transformed = code
        preprocessing_error: (
            tuple[type[BaseException], BaseException, TracebackType] | None
        ) = None
        try:
            transformed = self.shell.transform_cell(code)
        except BaseException as error:
            traceback_value = error.__traceback__
            if traceback_value is None:
                raise
            preprocessing_error = (
                type(error),
                error,
                traceback_value,
            )

        with capture_stdio(emitter), _replace_input():
            return await self.shell.run_cell_async(
                code,
                store_history=store_history,
                transformed_cell=transformed,
                preprocessing_exc_tuple=preprocessing_error,
            )

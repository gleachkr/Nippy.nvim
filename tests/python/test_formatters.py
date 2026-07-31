from __future__ import annotations

import sys
from collections.abc import Iterator
from contextlib import contextmanager
from types import SimpleNamespace

import pytest
from IPython.core.interactiveshell import InteractiveShell

from nippy_helper.formatters.base import FormatterManager
from nippy_helper.formatters.pandas import format_pandas
from nippy_helper.formatters.torch import (
    cheap_tensor_summary,
    forbidden_statistics,
)


class FakeTensor:
    shape = (32, 768)
    dtype = "torch.float16"
    device = "cuda:0"
    requires_grad = True
    layout = "torch.strided"
    names = (None, None)

    def __init__(self) -> None:
        self.called: list[str] = []

    def numel(self) -> int:
        return 24_576

    def __getattr__(self, name: str) -> object:
        if name in forbidden_statistics() or name in {"item", "cpu", "to"}:
            self.called.append(name)
            raise AssertionError(f"unsafe operation called: {name}")
        raise AttributeError(name)


def test_cheap_tensor_summary_does_not_compute_statistics() -> None:
    tensor = FakeTensor()

    assert cheap_tensor_summary(tensor) == (
        "Tensor[32, 768] float16 cuda:0\nnumel=24576 requires_grad=True"
    )
    assert tensor.called == []


def test_pandas_display_options_are_restored() -> None:
    options: dict[str, object] = {
        "display.width": 77,
        "display.max_rows": 99,
    }

    @contextmanager
    def option_context(*values: object) -> Iterator[None]:
        previous = dict(options)
        for index in range(0, len(values), 2):
            key = values[index]
            assert isinstance(key, str)
            options[key] = values[index + 1]
        try:
            yield
        finally:
            options.clear()
            options.update(previous)

    class Value:
        def __repr__(self) -> str:
            return f"width={options['display.width']}"

    module = SimpleNamespace(option_context=option_context)
    previous = sys.modules.get("pandas")
    sys.modules["pandas"] = module  # type: ignore[assignment]
    try:
        assert format_pandas(Value(), 120, 20) == "width=120"
    finally:
        if previous is None:
            del sys.modules["pandas"]
        else:
            sys.modules["pandas"] = previous

    assert options == {"display.width": 77, "display.max_rows": 99}

    class BrokenValue:
        def __repr__(self) -> str:
            assert options["display.width"] == 120
            raise RuntimeError("representation failed")

    sys.modules["pandas"] = module  # type: ignore[assignment]
    try:
        with pytest.raises(RuntimeError, match="representation failed"):
            format_pandas(BrokenValue(), 120, 20)
    finally:
        if previous is None:
            del sys.modules["pandas"]
        else:
            sys.modules["pandas"] = previous
    assert options == {"display.width": 77, "display.max_rows": 99}


def test_broken_formatter_falls_back_independently(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    shell = InteractiveShell()
    manager = FormatterManager(shell)

    def broken(*_arguments: object) -> str:
        raise RuntimeError("optional formatter broke")

    monkeypatch.setattr(
        "nippy_helper.formatters.base.format_pandas",
        broken,
    )
    value = SimpleNamespace(answer=42)

    with manager.activate(100, 20, {"pandas": "auto"}):
        rendered = manager._format("pandas", value)

    assert rendered == repr(value)
    assert manager.width == 80
    assert manager.height == 20

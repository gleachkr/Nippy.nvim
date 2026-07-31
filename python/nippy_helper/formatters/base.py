"""IPython formatter registry with request-local rendering settings."""

from __future__ import annotations

from collections.abc import Iterator, Mapping
from contextlib import contextmanager
from typing import Any

from IPython.core.interactiveshell import InteractiveShell

from .pandas import format_pandas
from .polars import format_polars
from .sympy import format_sympy
from .torch import format_tensor
from .xarray import format_xarray

_DEFAULTS: dict[str, object] = {
    "pandas": "auto",
    "polars": "auto",
    "sympy": True,
    "torch": {
        "lovely": "auto",
        "mode": "auto",
        "statistics": "cpu-small",
        "statistics_max_elements": 100_000,
        "values_max_elements": 32,
    },
    "xarray": "auto",
}

_REGISTRATIONS = {
    "pandas": (
        ("pandas.core.frame", "DataFrame"),
        ("pandas.core.series", "Series"),
    ),
    "polars": (
        ("polars.dataframe.frame", "DataFrame"),
        ("polars.series.series", "Series"),
    ),
    "sympy": (("sympy.core.basic", "Basic"),),
    "torch": (("torch", "Tensor"),),
    "xarray": (
        ("xarray.core.dataarray", "DataArray"),
        ("xarray.core.dataset", "Dataset"),
    ),
}


class FormatterManager:
    """Own deferred formatters and request-local width and policy hints."""

    def __init__(self, shell: InteractiveShell) -> None:
        self.shell = shell
        self.width = 80
        self.height = 20
        self.options: Mapping[str, object] = _DEFAULTS
        display_formatter: Any = shell.display_formatter
        plain = display_formatter.formatters["text/plain"]
        for name, registrations in _REGISTRATIONS.items():
            printer = self._printer(name)
            for module, type_name in registrations:
                plain.for_type_by_name(module, type_name, printer)

    def _printer(self, name: str) -> Any:
        def print_value(value: object, printer: Any, cycle: bool) -> None:
            if cycle:
                printer.text(f"<{type(value).__name__} ...>")
                return
            printer.text(self._format(name, value))

        return print_value

    def _enabled(self, name: str) -> bool:
        return self.options.get(name, _DEFAULTS[name]) is not False

    def _format(self, name: str, value: object) -> str:
        if not self._enabled(name):
            return repr(value)
        try:
            if name == "torch":
                raw = self.options.get("torch", _DEFAULTS["torch"])
                options = raw if isinstance(raw, Mapping) else {}
                return format_tensor(value, options)
            if name == "sympy":
                return format_sympy(value, self.width)
            if name == "pandas":
                return format_pandas(value, self.width, self.height)
            if name == "polars":
                return format_polars(value, self.width, self.height)
            if name == "xarray":
                return format_xarray(value, self.width, self.height)
        except BaseException:
            return repr(value)
        return repr(value)

    @contextmanager
    def activate(
        self,
        width: int,
        height: int,
        options: Mapping[str, object] | None,
    ) -> Iterator[None]:
        """Apply rendering hints for one locked helper request."""
        previous = (self.width, self.height, self.options)
        self.width = width
        self.height = height
        self.options = options or _DEFAULTS
        try:
            yield
        finally:
            self.width, self.height, self.options = previous

    def format_plain(self, value: object) -> str:
        """Ask IPython for text/plain under the active formatter policy."""
        display_formatter: Any = self.shell.display_formatter
        data, _metadata = display_formatter.format(value)
        plain = data.get("text/plain")
        return plain if isinstance(plain, str) else repr(value)

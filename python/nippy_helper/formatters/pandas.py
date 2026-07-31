"""Width-aware Pandas text representations."""

from __future__ import annotations

import importlib


def format_pandas(value: object, width: int, height: int) -> str:
    """Represent a Pandas value while restoring every display option."""
    pandas = importlib.import_module("pandas")
    column_width = max(10, min(80, width // 3))
    with pandas.option_context(
        "display.width",
        width,
        "display.max_rows",
        height,
        "display.max_columns",
        max(1, width // 12),
        "display.max_colwidth",
        column_width,
        "display.show_dimensions",
        "truncate",
    ):
        return repr(value)

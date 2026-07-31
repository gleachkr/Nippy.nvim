"""Compact Polars text representations."""

from __future__ import annotations

import importlib


def format_polars(value: object, width: int, height: int) -> str:
    """Represent a Polars value inside a temporary Config context."""
    polars = importlib.import_module("polars")
    columns = max(1, width // 12)
    with polars.Config(
        tbl_cols=columns,
        tbl_formatting="UTF8_FULL_CONDENSED",
        tbl_rows=height,
        tbl_width_chars=width,
    ):
        return repr(value)

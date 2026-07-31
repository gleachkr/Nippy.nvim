"""Width-aware Xarray text representations."""

from __future__ import annotations

import importlib


def format_xarray(value: object, width: int, height: int) -> str:
    """Represent an Xarray value while restoring its global options."""
    xarray = importlib.import_module("xarray")
    with xarray.set_options(
        display_expand_attrs=True,
        display_max_rows=height,
        display_width=width,
    ):
        return repr(value)

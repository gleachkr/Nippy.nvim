"""Unicode SymPy text representations."""

from __future__ import annotations

import importlib


def format_sympy(value: object, width: int) -> str:
    """Use multiline Unicode pretty-printing without importing names."""
    sympy = importlib.import_module("sympy")
    return str(
        sympy.pretty(
            value,
            num_columns=width,
            use_unicode=True,
            wrap_line=False,
        )
    )

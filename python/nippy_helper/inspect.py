"""Syntactically safe namespace inspection and explicit summaries."""

from __future__ import annotations

import ast
import importlib
import inspect
from collections.abc import Mapping

from .formatters import FormatterManager, tensor_metadata


class InspectionError(ValueError):
    """A rejected or unavailable inspection target."""


def _validate_node(node: ast.expr) -> None:
    if isinstance(node, ast.Name):
        return
    if isinstance(node, ast.Attribute):
        _validate_node(node.value)
        return
    raise InspectionError(
        "inspection accepts only an identifier or dotted attribute chain"
    )


def parse_expression(expression: str) -> ast.expr:
    """Parse and allowlist one identifier or dotted attribute chain."""
    try:
        parsed = ast.parse(expression, mode="eval")
    except SyntaxError as error:
        raise InspectionError(
            "inspection accepts only an identifier or dotted attribute chain"
        ) from error
    _validate_node(parsed.body)
    return parsed.body


def resolve_expression(
    expression: str,
    namespace: Mapping[str, object],
) -> object:
    """Resolve an allowlisted expression without invoking descriptors."""
    node = parse_expression(expression)

    def resolve(current: ast.expr) -> object:
        if isinstance(current, ast.Name):
            if current.id not in namespace:
                raise InspectionError(f"name is not defined: {current.id}")
            return namespace[current.id]
        if isinstance(current, ast.Attribute):
            parent = resolve(current.value)
            try:
                return inspect.getattr_static(parent, current.attr)
            except AttributeError as error:
                raise InspectionError(
                    f"attribute is not defined: {current.attr}"
                ) from error
        raise AssertionError("validated inspection node was not handled")

    return resolve(node)


def _type_name(value: object) -> str:
    value_type = type(value)
    if value_type.__module__ == "builtins":
        return value_type.__qualname__
    return f"{value_type.__module__}.{value_type.__qualname__}"


def _is_tensor(value: object) -> bool:
    return any(
        base.__name__ == "Tensor" and base.__module__.startswith("torch")
        for base in type(value).__mro__
    )


def inspect_value(
    expression: str,
    value: object,
    formatters: FormatterManager,
) -> str:
    """Build a concise inspection report for a resolved value."""
    lines = [expression, f"type: {_type_name(value)}"]
    if _is_tensor(value):
        lines.extend(
            f"{name}: {content}" for name, content in tensor_metadata(value)
        )
    else:
        representation = formatters.format_plain(value)
        if "\n" in representation:
            lines.append("value:")
            lines.extend(representation.splitlines())
        else:
            lines.append(f"value: {representation}")
    return "\n".join(lines)


def torchinfo_summary(value: object, width: int) -> str:
    """Build a structural torchinfo summary without a forward pass."""
    try:
        torch = importlib.import_module("torch")
        torchinfo = importlib.import_module("torchinfo")
    except (ImportError, RuntimeError) as error:
        raise InspectionError(
            "torchinfo summary requires both torch and torchinfo"
        ) from error

    module_type = torch.nn.Module
    if not isinstance(value, module_type):
        raise InspectionError("torchinfo summary requires a torch.nn.Module")

    column_width = max(8, min(25, width // 3))
    try:
        result = torchinfo.summary(
            value,
            col_width=column_width,
            verbose=0,
        )
    except Exception as error:
        raise InspectionError(f"torchinfo summary failed: {error}") from error
    return str(result)

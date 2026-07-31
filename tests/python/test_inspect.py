from __future__ import annotations

from types import SimpleNamespace

import pytest

from nippy_helper.inspect import (
    InspectionError,
    parse_expression,
    resolve_expression,
)


@pytest.mark.parametrize(
    "expression",
    ["value", "module.value", "root.branch.leaf"],
)
def test_inspection_accepts_identifiers_and_attribute_chains(
    expression: str,
) -> None:
    assert parse_expression(expression)


@pytest.mark.parametrize(
    "expression",
    [
        "call()",
        "items[0]",
        "left + right",
        "value := 1",
        "[item for item in items]",
        "lambda: value",
        "value = 1",
    ],
)
def test_inspection_rejects_evaluating_syntax(expression: str) -> None:
    with pytest.raises(InspectionError, match="only an identifier"):
        parse_expression(expression)


def test_dotted_resolution_does_not_invoke_descriptors() -> None:
    class Dangerous:
        @property
        def value(self) -> object:
            raise AssertionError("property was evaluated")

    descriptor = resolve_expression("target.value", {"target": Dangerous()})

    assert isinstance(descriptor, property)


def test_resolution_reports_missing_names_and_attributes() -> None:
    with pytest.raises(InspectionError, match="name is not defined"):
        resolve_expression("missing", {})

    namespace = {"root": SimpleNamespace()}
    with pytest.raises(InspectionError, match="attribute is not defined"):
        resolve_expression("root.missing", namespace)

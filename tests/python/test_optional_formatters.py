from __future__ import annotations

import pytest

from nippy_helper.formatters.pandas import format_pandas
from nippy_helper.formatters.polars import format_polars
from nippy_helper.formatters.sympy import format_sympy
from nippy_helper.formatters.torch import format_tensor
from nippy_helper.formatters.xarray import format_xarray
from nippy_helper.inspect import torchinfo_summary


def test_optional_sympy_formatter() -> None:
    sympy = pytest.importorskip("sympy")
    assert "x" in format_sympy(sympy.Symbol("x"), 80)


def test_optional_pandas_formatter() -> None:
    pandas = pytest.importorskip("pandas")
    previous = pandas.get_option("display.width")

    assert "x" in format_pandas(pandas.DataFrame({"x": [1]}), 80, 20)
    assert pandas.get_option("display.width") == previous


def test_optional_polars_formatter() -> None:
    polars = pytest.importorskip("polars")
    previous = polars.Config.state()

    assert "x" in format_polars(polars.DataFrame({"x": [1]}), 80, 20)
    assert polars.Config.state() == previous


def test_optional_xarray_formatter() -> None:
    xarray = pytest.importorskip("xarray")
    previous = dict(xarray.get_options())

    assert "1" in format_xarray(xarray.DataArray([1]), 80, 20)
    assert dict(xarray.get_options()) == previous


def test_optional_lovely_formatter_does_not_monkey_patch() -> None:
    torch = pytest.importorskip("torch")
    pytest.importorskip("lovely_tensors")
    patched_before = "_plain_repr" in torch.Tensor.__dict__

    rendered = format_tensor(torch.tensor([1.0]), {"mode": "lovely"})

    assert rendered
    assert ("_plain_repr" in torch.Tensor.__dict__) == patched_before


def test_optional_torchinfo_summary_does_not_run_forward() -> None:
    torch = pytest.importorskip("torch")
    pytest.importorskip("torchinfo")

    class Model(torch.nn.Module):
        def __init__(self) -> None:
            super().__init__()
            self.linear = torch.nn.Linear(2, 1)

        def forward(self, _value: object) -> object:
            raise AssertionError("forward pass was executed")

    assert "Linear" in torchinfo_summary(Model(), 100)

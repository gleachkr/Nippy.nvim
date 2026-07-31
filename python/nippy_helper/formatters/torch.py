"""Safe PyTorch metadata and optional Lovely Tensors formatting."""

from __future__ import annotations

import importlib
from collections.abc import Mapping, Sequence
from typing import Any

_FORBIDDEN_STATISTICS = {"min", "max", "mean", "std", "isnan", "isinf"}


def _short(value: object, prefix: str) -> str:
    text = str(value)
    return text.removeprefix(prefix)


def _shape(value: object) -> tuple[object, ...]:
    tensor: Any = value
    shape = tensor.shape
    if isinstance(shape, Sequence):
        return tuple(shape)
    return tuple(shape)  # type: ignore[arg-type]


def tensor_metadata(value: object) -> list[tuple[str, str]]:
    """Read metadata without reductions, transfers, or synchronization."""
    tensor: Any = value
    shape = _shape(tensor)
    metadata = [
        ("shape", str(shape)),
        ("dtype", str(tensor.dtype)),
        ("device", str(tensor.device)),
    ]
    requires_grad = getattr(tensor, "requires_grad", None)
    if requires_grad is not None:
        metadata.append(("requires_grad", str(bool(requires_grad)).lower()))
    layout = getattr(tensor, "layout", None)
    if layout is not None and str(layout) != "torch.strided":
        metadata.append(("layout", _short(layout, "torch.")))
    names = getattr(tensor, "names", None)
    if names and any(name is not None for name in names):
        metadata.append(("names", str(tuple(names))))
    return metadata


def cheap_tensor_summary(value: object) -> str:
    """Return a tensor summary without value-dependent tensor operations."""
    tensor: Any = value
    shape = _shape(tensor)
    dimensions = ", ".join(str(dimension) for dimension in shape)
    dtype = _short(tensor.dtype, "torch.")
    device = str(tensor.device)
    numel = tensor.numel()
    requires_grad = bool(getattr(tensor, "requires_grad", False))

    first = f"Tensor[{dimensions}] {dtype} {device}"
    second = f"numel={numel} requires_grad={requires_grad}"
    layout = getattr(tensor, "layout", None)
    if layout is not None and str(layout) != "torch.strided":
        second += f" layout={_short(layout, 'torch.')}"
    names = getattr(tensor, "names", None)
    if names and any(name is not None for name in names):
        second += f" names={tuple(names)}"
    return first + "\n" + second


def _lovely_allowed(value: object, options: Mapping[str, object]) -> bool:
    tensor: Any = value
    lovely = options.get("lovely", "auto")
    if lovely is False:
        return False

    statistics = options.get("statistics", "cpu-small")
    if statistics == "never":
        return False
    if statistics == "always":
        return True

    maximum = options.get("statistics_max_elements", 100_000)
    if not isinstance(maximum, int):
        return False
    if tensor.numel() > maximum:
        return False
    if statistics == "small":
        return True

    device = tensor.device
    return getattr(device, "type", str(device)) == "cpu"


def format_tensor(value: object, options: Mapping[str, object]) -> str:
    """Apply the configured tensor policy, falling back to the cheap path."""
    mode = options.get("mode", "auto")
    if mode == "native":
        return repr(value)
    if mode == "cheap":
        return cheap_tensor_summary(value)
    if mode != "lovely" and not _lovely_allowed(value, options):
        return cheap_tensor_summary(value)

    try:
        lovely_tensors: Any = importlib.import_module("lovely_tensors")
        lovely = lovely_tensors.lovely
        return str(lovely(value, color=False, show_histogram=False))
    except Exception:
        return cheap_tensor_summary(value)


def forbidden_statistics() -> frozenset[str]:
    """Expose the prohibited operation names for focused regression tests."""
    return frozenset(_FORBIDDEN_STATISTICS)

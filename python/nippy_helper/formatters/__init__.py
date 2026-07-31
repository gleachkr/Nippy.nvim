"""Lazy scientific formatter integration for Nippy."""

from .base import FormatterManager
from .torch import cheap_tensor_summary, tensor_metadata

__all__ = [
    "FormatterManager",
    "cheap_tensor_summary",
    "tensor_metadata",
]

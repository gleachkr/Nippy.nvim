"""Python support code for nippy.nvim."""

from .capture import ProtocolWriter
from .protocol import (
    MAX_LINE_BYTES,
    MAX_REQUEST_ID,
    VERSION,
    ProtocolError,
    decode_line,
    encode_line,
    validate_message,
)
from .shell import ExecutionCore, NippyInputUnsupported

__all__ = [
    "ExecutionCore",
    "MAX_LINE_BYTES",
    "MAX_REQUEST_ID",
    "VERSION",
    "NippyInputUnsupported",
    "ProtocolError",
    "ProtocolWriter",
    "decode_line",
    "encode_line",
    "validate_message",
]

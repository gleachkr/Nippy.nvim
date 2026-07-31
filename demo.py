# ruff: noqa: B018, E402, F704
"""Interactive tour of Nippy's text and scientific rendering.

Open this file in the flake dev shell and press Enter on each cell. Use
<Leader>nA to run everything, or <Leader>nr for a clean run. The final cell
fails intentionally so Nippy can show a traceback and source diagnostic.

After running, edit a cell to see its output become stale. Editing an early
cell also marks later output as "upstream changed". Restarting the helper with
:NippyRestart marks retained output as belonging to the previous session.
"""

# %% [ordered streams and displays]
import sys

from IPython.display import display

print("stdout: Nippy preserves ordered stream output")
display(
    {
        "text/plain": (
            "display: explicit text/plain payloads render inline\n"
            "         and can contain multiple Unicode rows: λ · π · ∑"
        )
    },
    raw=True,
)
print("stderr: warnings receive their own highlight", file=sys.stderr)
{"status": "ready", "features": ["streams", "display", "result"]}

# %% [SymPy: Unicode mathematical layout]
import sympy as sp

x = sp.Symbol("x")
identity = sp.Eq(
    sp.Integral(sp.exp(-(x**2)), (x, -sp.oo, sp.oo)),
    sp.sqrt(sp.pi),
    evaluate=False,
)
identity

# %% [Pandas: width-aware tables]
import pandas as pd

sales = pd.DataFrame(
    {
        "day": pd.date_range("2026-07-27", periods=6, freq="h"),
        "region": ["north", "south", "east", "west", "north", "east"],
        "units": [12, 19, 7, 15, 23, 11],
        "price": [3.5, 4.0, 5.25, 3.75, 4.5, 5.0],
    }
)
sales.assign(revenue=sales["units"] * sales["price"])

# %% [Polars: compact Unicode tables]
import polars as pl

measurements = pl.DataFrame(
    {
        "sensor": ["α", "β", "γ", "δ"],
        "score": [0.81, 0.93, 0.76, 0.88],
        "online": [True, True, False, True],
    }
).with_columns((pl.col("score") * 100).round(1).alias("percent"))
measurements

# %% [Xarray: labelled multidimensional data]
import numpy as np
import xarray as xr

temperature = xr.DataArray(
    np.array([[18.2, 19.1, 20.4], [21.0, 22.3, 23.1]]),
    coords={"city": ["Oslo", "Rome"], "hour": ["08:00", "12:00", "16:00"]},
    dims=("city", "hour"),
    name="temperature",
    attrs={"units": "°C", "source": "Nippy demo"},
)
temperature

# %% [PyTorch and Lovely Tensors]
import torch

_ = torch.manual_seed(7)
activations = torch.randn(3, 4, requires_grad=True)
activations

# Put the cursor on "activations" and press <Leader>ni. NippyInspect opens a
# safe metadata report without reducing, copying, or synchronizing the tensor.

# %% [torchinfo structural summaries]
from torch import nn

model = nn.Sequential(
    nn.Linear(8, 16),
    nn.ReLU(),
    nn.Linear(16, 4),
    nn.Softmax(dim=-1),
)
model

# Put the cursor on "model" and press <Leader>ns. NippySummary opens an
# explicit torchinfo report without guessing input or running a forward pass.

# %% [persistent namespace and top-level await]
import asyncio

await asyncio.sleep(0.05)
revenue_total = sales["units"].mul(sales["price"]).sum()
f"The earlier Pandas cell is still live: total revenue = {revenue_total:.2f}"

# %% [bounded inline output]
for number in range(1, 26):
    print(f"log {number:02d} │ {'■' * (number % 8 + 1)}")

print("Press <Leader>no to open every retained line in a scratch buffer.")


# %% [structured traceback and diagnostic]
def normalized_ratio(numerator: float, denominator: float) -> float:
    return numerator / denominator


normalized_ratio(42.0, 0.0)

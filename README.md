# nippy.nvim

<img width="1200" height="720" alt="demo" src="https://github.com/user-attachments/assets/c63e768b-fc25-4f7c-be58-c849e281f2e1" />

Nippy is a tiny IPython notebook environment for Neovim. It executes
`# %%` cells from ordinary Python files and renders output as virtual lines.

## Requirements

The Python interpreter selected for a buffer must have IPython installed:

```sh
python -m pip install ipython
```

Scientific libraries improve rendering, but they're optional and discovered 
lazily. Their absence does not affect ordinary Python execution.

## Installation

### lazy.nvim

```lua
{
  "gleackr/nippy.nvim",
  config = function()
    require("nippy").setup()
  end,
}
```

### Nix flakes

Add this repository as an input, then use its package directly:

```nix
{
  inputs.nippy.url = "github:gleachkr/nippy.nvim";

  outputs = { nixpkgs, nippy, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in {
      packages.${system}.neovim = pkgs.wrapNeovimUnstable
        pkgs.neovim-unwrapped {
          plugins = [ nippy.packages.${system}.nippy-nvim ];
        };
    };
}
```

The default overlay also exports `nippy-nvim`:

```nix
pkgs = import nixpkgs {
  inherit system;
  overlays = [ nippy.overlays.default ];
};
```

The package includes Lua, the Python helper, and Neovim help. It deliberately
does not include a Python runtime because Nippy must respect project virtual
environments and explicit interpreter configuration.

## Setup

Call `setup()` once:

```lua
require("nippy").setup({
  -- An executable, argv-style command, or function returning either.
  python = nil,

  -- Only matching Python buffers are attached.
  pattern = "*.py",

  stale = {
    debounce_ms = 100,
  },

  output = {
    max_inline_lines = 20,
    max_line_width = "window",
    overflow = "truncate",
    leftcol = true,
    left_bar = "▌",
    pad_background = true,
    pad_extra = 1,
    background = "auto",
    highlights = nil,
    stale_marker = "stale",
  },
})
```

Nippy recognizes markers like:

```python
# %%
value = 21 * 2
value

# %% A labelled cell
print(value)
```

Text before the first marker is also an implicit cell. Nippy attaches to 
supported buffers but never starts Python or executes code merely because a 
file was opened. A session starts lazily on the first execution or inspection 
request.

See `:help nippy-configuration` for every option and its validation rules.

## Suggested mappings

Nippy installs commands but no mappings. So you might want, for example:

```lua
local nippy = require("nippy")

vim.keymap.set("n", "<leader>nr", nippy.run_cell,
  { desc = "Nippy: run cell" })
vim.keymap.set("n", "<leader>nn", nippy.run_cell_advance,
  { desc = "Nippy: run cell and advance" })
vim.keymap.set("n", "<leader>na", nippy.run_all,
  { desc = "Nippy: run all cells" })
vim.keymap.set("n", "<leader>ni", nippy.interrupt,
  { desc = "Nippy: interrupt" })
vim.keymap.set("n", "<leader>no", nippy.open_output,
  { desc = "Nippy: open full output" })
vim.keymap.set("n", "K", function()
  nippy.inspect(0)
end, { desc = "Nippy: inspect value" })
```

## Commands

| Command | Action |
| --- | --- |
| `:NippyStart` | Start this buffer's session. |
| `:NippyStop` | Stop it and retain output as stale. |
| `:NippyRestart` | Replace the session and namespace. |
| `:NippyInterrupt` | Send `SIGINT` to active execution. |
| `:NippyRunCell` | Run the cell under the cursor. |
| `:NippyRunCellAdvance` | Run it and move to the next cell. |
| `:NippyRunAbove` | Run cells strictly above the cursor. |
| `:NippyRunAll` | Run all cells from top to bottom. |
| `:NippyRestartRunAll` | Restart, then run every cell. |
| `:NippyInspect [name]` | Inspect a safe live value. |
| `:NippySummary [name]` | Request an explicit torchinfo summary. |
| `:NippyOpenOutput` | Open complete retained cell output. |
| `:NippyClearCell` | Clear current output and diagnostics. |
| `:NippyClearAll` | Clear all output and diagnostics. |

The public Lua module exposes corresponding functions for user mappings and
configuration code.

## Output and notebook state

Only one cell executes at a time per buffer. Queued commands capture exact
source snapshots, so later edits do not silently change queued work.

Inline output is limited by `output.max_inline_lines`. Complete retained text
can be opened with `:NippyOpenOutput`. Incoming data is bounded by these byte
limits:

```lua
limits = {
  max_event_bytes = 256 * 1024,
  max_cell_bytes = 1024 * 1024,
  max_traceback_bytes = 256 * 1024,
  max_retained_bytes = 8 * 1024 * 1024,
}
```

The oldest retained cell output is discarded first when the per-buffer limit
is reached. The protocol itself rejects records larger than 1 MiB.

## Scientific formatting

Nippy has isolated, lazy formatters for SymPy, Pandas, Polars, Xarray, Torch,
and Lovely Tensors. The cheap Torch path reads metadata but avoids reductions
and synchronization. See `:help nippy-formatters` before enabling expensive
statistics for large or accelerator-backed tensors.

## Python selection and virtual environments

The interpreter is selected in this order:

1. `python` from `setup()`, including a `python(bufnr)` callback;
2. `$VIRTUAL_ENV/bin/python`;
3. `.venv/bin/python` under the project root;
4. `python3`; and
5. `python`.

A configured value can be an executable string or an argv-style list. Nippy
resolves the list's first item and appends its own Python arguments without
shell parsing. A resolver function may return either form.

The working directory is the nearest ancestor containing `.git`,
`pyproject.toml`, `setup.cfg`, `setup.py`, or `requirements.txt`. Otherwise it
is the source file's directory.

Check the selected interpreter directly when startup fails:

```sh
/path/to/python -c 'import IPython; print(IPython.__version__)'
```

For a project environment, either activate it before Neovim starts or set an
explicit resolver:

```lua
require("nippy").setup({
  python = function(bufnr)
    local file = vim.api.nvim_buf_get_name(bufnr)
    local root = vim.fs.root(file, { "pyproject.toml", ".git" })
    return root and (root .. "/.venv/bin/python") or "python3"
  end,
})
```

Nippy reports helper import errors and captured helper stderr. If IPython is
installed in a different environment, changing Neovim's Python provider has no
effect; configure Nippy's interpreter instead.

On Linux, an argv-style command can run the helper through Bubblewrap. This
example exposes the host filesystem read-only and provides an isolated,
writable `/tmp`:

```lua
local python = vim.fn.exepath("python3")
assert(python ~= "", "python3 not found")

require("nippy").setup({
  python = {
    "bwrap",
    "--die-with-parent",
    "--ro-bind", "/", "/",
    "--dev", "/dev",
    "--proc", "/proc",
    "--tmpfs", "/tmp",
    python,
  },
})
```

Add `"--unshare-net"` before `python` to remove network access as well. The
exact policy is yours: Python still sees all files, devices, and services that
the wrapper exposes. The wrapper must also preserve file descriptor 3 and
forward signals for Nippy's protocol and interrupt support.

## Security

By default, Nippy executes Python with your normal user privileges. Nippy does
not create or validate a sandbox. Only execute code you trust unless you have
configured and verified an external isolation command such as Bubblewrap.

Opening a Python file attaches cell metadata but does not execute code. There
is no run-on-save option. Execution, inspection, and summary operations all
require an explicit user action. `input()` is unsupported because helper stdin
is reserved for protocol requests.

Inspection syntax restrictions reduce accidental evaluation but are not a
sandbox boundary: Python attribute access can itself run user code.

## Limitations

- Windows interruption is unsupported.
- Rich media, mutable display IDs, interactive input, and persisted outputs
  are outside the MVP.
- Output emitted by background threads after a cell completes may be ignored.
- Markdown cell annotations have no special behavior.

## Help and development

Run `:help nippy.nvim` for the complete reference.

The managed development shell contains all optional scientific dependencies:

```sh
nix develop
nix run .#test
nix flake check
nix fmt flake.nix
```

`nix run .#test` runs the Lua and Python suites. `nix flake check` also runs
formatting, linting, type checking, package builds, help generation, and the
package-consumption check. See `docs/acceptance.md` for MVP evidence and the
manual release checklist.

# MVP acceptance

This document maps every MVP criterion in `DESIGN.md` to automated evidence
and provides the manual release procedure. The automated suite is
authoritative for regressions; the manual pass checks the integrated editor
experience.

## Automated evidence

1. Opening a Python file with `# %%` cells is covered by marker and attachment
   tests in `cells_spec.lua`.
2. Persistent IPython execution is covered by `test_ipython_smoke.py` and the
   real-helper session test.
3. Streams, errors, and final results are covered by `test_shell.py`,
   `execution_spec.lua`, and renderer tests.
4. Ordered and advancing execution is covered by queue, run-all, and
   run-advance tests.
5. Execution counts are covered by shell event and execution rendering tests.
6. Locally edited output is covered by the local edit and revert state test.
7. Upstream-stale output is covered by the upstream change and selective
   rerun test.
8. Cell-local positions are covered by diagnostic offset and real-helper
   error tests.
9. Interruption is covered by the real-helper interrupt-and-reuse test.
10. Restart and rerun is covered by the restart-run-all lifecycle test.
11. Long output is covered by output-limit and read-only scratch tests.
12. Independence from Jupyter and remote hosts is covered by helper smoke
    tests and the Nix consumer check.

Additional release invariants have direct tests:

- `init_spec.lua` verifies that attachment does not execute code.
- Unsupported filetypes and paths remain unattached.
- `protocol_spec.lua` and `test_protocol.py` validate all shared fixtures,
  request IDs, message types, framing, and maximum sizes.
- Session tests cover buffer cleanup, explicit stops, crashes, and restarts.
- Configuration tests audit every resource-limit default.

## Manual release procedure

Run this from a clean checkout in the development shell:

```sh
nix develop
nix flake check
nvim -u tests/manual_init.lua demo.py
```

The manual mappings use Space as `<Leader>`.

1. Confirm opening `demo.py` creates no output and starts no Python process.
2. Press `<Leader>nn` on the first cell. Confirm ordered stdout, display,
   stderr, and a final result appear, then the cursor advances.
3. Run the next cell with `<Leader>nr`. Confirm its `Out [n]` count follows
   the first cell's count and Unicode SymPy text is readable.
4. Press `<Leader>nA`. Confirm cells execute from top to bottom and retain the
   namespace used by the top-level-await cell.
5. Edit the Pandas cell. Confirm its prior output is labelled `edited`.
6. Edit the first cell. Confirm later output is labelled `upstream changed`.
7. Undo both edits. Confirm matching output returns to fresh presentation.
8. In the bounded-output cell, press `<Leader>no`. Confirm a read-only scratch
   buffer contains every line in event order.
9. Change the final denominator to `0.0` if necessary and run the cell.
   Confirm the diagnostic points to the call in that cell and the traceback is
   available in complete output.
10. Temporarily replace a cell body with this code and run it:

    ```python
    import time
    while True:
        time.sleep(0.1)
    ```

    Press `<Leader>nx`, restore the cell, and run it again. Confirm the first
    request is interrupted and the same session remains usable.
11. Put the cursor on `activations` and press `<Leader>ni`. Confirm a
    read-only inspection view opens without changing execution count.
12. Put the cursor on `model` and press `<Leader>ns`. Confirm torchinfo opens
    without a model forward pass.
13. Press `<Leader>nR`. Confirm old output becomes `previous session` and is
    replaced as cells rerun in the new namespace.
14. Open a Lua file in another window. Confirm Nippy does not attach or add
    output to it.
15. Quit Neovim. Confirm no `nippy_helper` process remains.

Record the date, operating system, Neovim version, Python version, IPython
version, commit, and any deviations in the release notes. Do not mark a
release ready if any step is skipped or relies on automatic code execution.

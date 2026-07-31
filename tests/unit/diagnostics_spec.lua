local cells = require("nippy.cells")
local config = require("nippy.config")
local diagnostics = require("nippy.diagnostics")

local cases = {}

local function with_model(lines, callback)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  local model = assert(cells.attach(bufnr, config.defaults()))

  local passed, err = pcall(callback, bufnr, model)
  cells.detach(bufnr)
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end
  assert(passed, err)
end

local function error_event(frames)
  return {
    exception_type = "SyntaxError",
    frames = frames,
    message = "invalid syntax",
  }
end

function cases.test_explicit_cell_offsets_and_non_cell_frames()
  with_model({
    "# %%",
    "value = 1",
    "value / 0",
    "# %%",
    "other = 2",
  }, function(bufnr, model)
    local cell = model.cells[1]
    local filename = "/tmp/notebook.py"
    assert(diagnostics.set_error(
      model,
      {
        cell_id = cell.id,
        filename = filename,
      },
      error_event({
        {
          cell = true,
          column = 1,
          filename = filename,
          line = 2,
        },
        {
          cell = false,
          column = 1,
          filename = "/tmp/imported.py",
          line = 20,
        },
      })
    ))

    local values = vim.diagnostic.get(bufnr, {
      namespace = diagnostics.namespace,
    })
    assert(#values == 1)
    assert(values[1].lnum == 2)
    assert(values[1].col == 0)
    assert(values[1].message == "SyntaxError: invalid syntax")

    local marks = vim.api.nvim_buf_get_extmarks(
      bufnr,
      diagnostics.error_namespace,
      0,
      -1,
      { details = true }
    )
    assert(#marks == 1)
    assert(marks[1][2] == 2)
    local virtual_line = marks[1][4].virt_lines[1]
    assert(virtual_line[1][1] == "▌ ")
    assert(
      virtual_line[2][1]:find("↳ SyntaxError: invalid syntax", 1, true)
    )
  end)
end

function cases.test_implicit_cell_and_unicode_columns_are_mapped()
  with_model({ "é =" }, function(bufnr, model)
    local cell = model.cells[1]
    assert(diagnostics.set_error(
      model,
      {
        cell_id = cell.id,
        filename = "/tmp/notebook.py",
      },
      error_event({
        {
          cell = true,
          column = 3,
          filename = "/tmp/notebook.py",
          line = 1,
        },
      })
    ))

    local values = vim.diagnostic.get(bufnr, {
      namespace = diagnostics.namespace,
    })
    assert(#values == 1)
    assert(values[1].lnum == 0)
    assert(values[1].col == 3)
  end)
end

function cases.test_clearing_one_cell_preserves_other_diagnostics()
  with_model({
    "# %%",
    "one =",
    "# %%",
    "two =",
  }, function(bufnr, model)
    for index, cell in ipairs(model.cells) do
      assert(diagnostics.set_error(
        model,
        {
          cell_id = cell.id,
          filename = "/tmp/notebook.py",
        },
        error_event({
          {
            cell = true,
            column = 6,
            filename = "/tmp/notebook.py",
            line = 1,
          },
        })
      ))
      assert(#vim.diagnostic.get(bufnr, {
        namespace = diagnostics.namespace,
      }) == index)
    end

    assert(diagnostics.clear(model, model.cells[1].id))
    local values = vim.diagnostic.get(bufnr, {
      namespace = diagnostics.namespace,
    })
    assert(#values == 1)
    assert(values[1].lnum == 3)
    local marks = vim.api.nvim_buf_get_extmarks(
      bufnr,
      diagnostics.error_namespace,
      0,
      -1,
      {}
    )
    assert(#marks == 1)
    assert(marks[1][2] == 3)

    assert(diagnostics.clear_all(model))
    marks = vim.api.nvim_buf_get_extmarks(
      bufnr,
      diagnostics.error_namespace,
      0,
      -1,
      {}
    )
    assert(#marks == 0)
  end)
end

return cases

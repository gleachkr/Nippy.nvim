local cells = require("nippy.cells")
local nippy = require("nippy")
local session = require("nippy.session")

local cases = {}

function cases.test_setup_attaches_python_buffers_but_does_not_execute()
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(bufnr, vim.fn.tempname() .. ".py")
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "answer = 42" })
  vim.bo[bufnr].filetype = "lua"

  nippy.setup({
    output = {
      background = false,
    },
  })
  assert(cells.get(bufnr) == nil)
  assert(session.get(bufnr) == nil)

  vim.bo[bufnr].filetype = "python"
  local model = cells.get(bufnr)
  assert(model ~= nil)
  assert(#model.cells == 1)
  assert(model.states[model.cells[1].id].status == "unrun")
  assert(model.rendering[model.cells[1].id].output_mark == nil)
  assert(session.get(bufnr) == nil)

  nippy.detach(bufnr)
  vim.api.nvim_buf_delete(bufnr, { force = true })
end

function cases.test_setup_ignores_python_buffers_outside_pattern()
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(bufnr, vim.fn.tempname() .. ".txt")
  nippy.setup({
    output = {
      background = false,
    },
  })

  vim.bo[bufnr].filetype = "python"
  assert(cells.get(bufnr) == nil)
  vim.api.nvim_buf_delete(bufnr, { force = true })
end

function cases.test_unsupported_buffer_remains_inert()
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(bufnr, vim.fn.tempname() .. ".py")
  vim.bo[bufnr].filetype = "lua"
  nippy.setup({
    output = {
      background = false,
    },
  })

  assert(cells.get(bufnr) == nil)
  local started, err = nippy.run_cell(bufnr, 0)
  assert(started == nil)
  assert(err == "buffer is not attached")
  assert(session.get(bufnr) == nil)
  vim.api.nvim_buf_delete(bufnr, { force = true })
end

function cases.test_public_clear_operations_require_attached_cells()
  local bufnr = vim.api.nvim_create_buf(false, true)
  local cleared, err = nippy.clear_cell(bufnr, 0)
  assert(cleared == nil)
  assert(err == "no attached cell at row")

  cleared, err = nippy.clear_all(bufnr)
  assert(cleared == nil)
  assert(err == "buffer is not attached")
  vim.api.nvim_buf_delete(bufnr, { force = true })
end

function cases.test_setup_installs_session_commands()
  nippy.setup({
    output = {
      background = false,
    },
  })

  for _, name in ipairs({
    "NippyStart",
    "NippyStop",
    "NippyRestart",
    "NippyInterrupt",
    "NippyRunCell",
    "NippyRunCellAdvance",
    "NippyRunAbove",
    "NippyRunAll",
    "NippyRestartRunAll",
    "NippyInspect",
    "NippySummary",
    "NippyOpenOutput",
    "NippyClearCell",
    "NippyClearAll",
  }) do
    assert(vim.fn.exists(":" .. name) == 2, name)
  end
end

function cases.test_setup_reports_invalid_configuration()
  local passed, err = pcall(nippy.setup, {
    output = {
      overflow = "wrap",
    },
  })

  assert(passed == false)
  assert(tostring(err):find("output.overflow", 1, true))
end

return cases

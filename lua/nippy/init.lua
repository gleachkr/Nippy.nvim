local config = require("nippy.config")
local cells = require("nippy.cells")
local commands = require("nippy.commands")
local diagnostics = require("nippy.diagnostics")
local execution = require("nippy.execution")
local highlights = require("nippy.highlights")
local inspection = require("nippy.inspection")
local output = require("nippy.output")
local render = require("nippy.render")
local session = require("nippy.session")
local view = require("nippy.view")

local M = {}

local group

local function matches_pattern(bufnr, pattern)
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name == "" then
    return false
  end

  local expression = vim.fn.glob2regpat(pattern)
  return vim.fn.match(name, expression) >= 0
end

local function attach_python_buffers(options)
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if
      vim.api.nvim_buf_is_loaded(bufnr)
      and vim.bo[bufnr].filetype == "python"
      and matches_pattern(bufnr, options.pattern)
    then
      cells.attach(bufnr, options)
    end
  end
end

function M.setup(options)
  local validated, err = config.setup(options)
  if not validated then
    error("nippy: " .. err, 2)
  end

  highlights.setup(validated.output)

  group = vim.api.nvim_create_augroup("Nippy", { clear = true })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = "python",
    callback = function(event)
      local active = config.get()
      if not matches_pattern(event.buf, active.pattern) then
        return
      end

      local attached, attach_err = cells.attach(event.buf, active)
      if not attached then
        vim.notify("nippy: " .. attach_err, vim.log.levels.ERROR)
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(event)
      execution.cancel(event.buf)
      session.stop(event.buf)
      view.close(event.buf)
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = session.stop_all,
  })

  commands.setup()
  attach_python_buffers(validated)
  return validated
end

function M.attach(bufnr)
  return cells.attach(bufnr, config.get())
end

function M.detach(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  execution.cancel(bufnr)
  session.stop(bufnr)
  return cells.detach(bufnr)
end

function M.start(bufnr, callback)
  return session.start(bufnr, callback)
end

function M.stop(bufnr)
  return execution.stop(bufnr)
end

function M.restart(bufnr, callback)
  return execution.restart(bufnr, callback)
end

function M.interrupt(bufnr)
  return execution.interrupt(bufnr)
end

function M.run_cell(bufnr, row)
  return execution.run_cell(bufnr, row)
end

function M.run_cell_advance(bufnr, row, winid)
  return execution.run_cell_advance(bufnr, row, winid)
end

function M.run_above(bufnr, row)
  return execution.run_above(bufnr, row)
end

function M.run_all(bufnr)
  return execution.run_all(bufnr)
end

function M.restart_run_all(bufnr)
  return execution.restart_run_all(bufnr)
end

function M.inspect(bufnr, expression)
  return inspection.inspect(bufnr, expression)
end

function M.summary(bufnr, expression)
  return inspection.summary(bufnr, expression)
end

function M.get_cells(bufnr)
  local model = cells.get(bufnr or vim.api.nvim_get_current_buf())
  return model and model.cells or nil
end

function M.clear_cell(bufnr, row)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  row = row or vim.api.nvim_win_get_cursor(0)[1] - 1
  local cell = cells.at_row(bufnr, row)
  if not cell then
    return nil, "no attached cell at row"
  end

  local model = cells.get(bufnr)
  render.clear(bufnr, cell)
  output.clear(model, cell.id)
  diagnostics.clear(model, cell.id)
  return true
end

function M.open_output(bufnr, row)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  row = row or vim.api.nvim_win_get_cursor(0)[1] - 1
  local cell = cells.at_row(bufnr, row)
  if not cell then
    return nil, "no attached cell at row"
  end
  return output.open(bufnr, cell.id)
end

function M.clear_all(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not render.clear_all(bufnr) then
    return nil, "buffer is not attached"
  end

  local model = cells.get(bufnr)
  output.clear_all(model)
  diagnostics.clear_all(model)
  return true
end

return M

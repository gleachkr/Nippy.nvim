local render = require("nippy.render")

local M = {}

local error_namespace = vim.api.nvim_create_namespace("nippy-error-cells")
local namespace = vim.api.nvim_create_namespace("nippy-diagnostics")

local overflow_values = {
  scroll = "scroll",
  truncate = "trunc",
}

local function frame_is_local(frame, job)
  if frame.cell ~= nil then
    return frame.cell == true
  end
  return frame.filename == job.filename
end

local function byte_column(text, column)
  if column == vim.NIL or column == nil then
    return 0
  end

  local character = math.max(0, column - 1)
  local success, value = pcall(vim.str_byteindex, text, character)
  if success then
    return value
  end
  return character
end

local function window_width(bufnr)
  local windows = vim.fn.win_findbuf(bufnr)
  if #windows > 0 then
    return vim.api.nvim_win_get_width(windows[1])
  end
  return vim.o.columns
end

local function render_errors(model, diagnostics)
  vim.api.nvim_buf_clear_namespace(model.bufnr, error_namespace, 0, -1)
  for _, diagnostic in ipairs(diagnostics) do
    local virtual_lines = render.build({
      {
        kind = "error",
        text = "↳ " .. diagnostic.message,
      },
    }, model.config.output, window_width(model.bufnr))
    vim.api.nvim_buf_set_extmark(
      model.bufnr,
      error_namespace,
      diagnostic.lnum,
      0,
      {
        right_gravity = false,
        strict = false,
        virt_lines = virtual_lines,
        virt_lines_leftcol = model.config.output.leftcol,
        virt_lines_overflow = overflow_values[model.config.output.overflow],
      }
    )
  end
end

local function refresh(model)
  local diagnostics = {}
  for _, cell in ipairs(model.cells) do
    local record = model.states[cell.id]
    if record and record.diagnostics then
      vim.list_extend(diagnostics, record.diagnostics)
    end
  end
  vim.diagnostic.set(namespace, model.bufnr, diagnostics, {})
  render_errors(model, diagnostics)
  return diagnostics
end

function M.clear(model, cell_id)
  if not model or not model.states[cell_id] then
    return false
  end

  model.states[cell_id].diagnostics = {}
  refresh(model)
  return true
end

function M.clear_all(model)
  if not model then
    return false
  end

  for _, record in pairs(model.states) do
    record.diagnostics = {}
  end
  vim.diagnostic.reset(namespace, model.bufnr)
  vim.api.nvim_buf_clear_namespace(model.bufnr, error_namespace, 0, -1)
  return true
end

function M.set_error(model, job, event)
  local cell
  for _, candidate in ipairs(model.cells) do
    if candidate.id == job.cell_id then
      cell = candidate
      break
    end
  end
  if not cell or not model.states[job.cell_id] then
    return false
  end

  local message = event.exception_type
  if event.message ~= "" then
    message = message .. ": " .. event.message
  end

  local diagnostics = {}
  for _, frame in ipairs(event.frames) do
    if frame_is_local(frame, job) then
      local row = cell.source_start_row + frame.line - 1
      if row >= cell.source_start_row and row < cell.end_row then
        local line = vim.api.nvim_buf_get_lines(
          model.bufnr,
          row,
          row + 1,
          false
        )[1] or ""
        local column = byte_column(line, frame.column)
        table.insert(diagnostics, {
          bufnr = model.bufnr,
          code = event.exception_type,
          col = math.min(column, #line),
          end_col = math.min(column + 1, #line),
          end_lnum = row,
          lnum = row,
          message = message,
          severity = vim.diagnostic.severity.ERROR,
          source = "nippy",
        })
      end
    end
  end

  model.states[job.cell_id].diagnostics = diagnostics
  model.diagnostics_refresh = refresh
  refresh(model)
  return true
end

function M.refresh(model)
  if not model then
    return false
  end
  refresh(model)
  return true
end

function M.detach(model)
  if not model then
    return false
  end
  vim.diagnostic.reset(namespace, model.bufnr)
  vim.api.nvim_buf_clear_namespace(model.bufnr, error_namespace, 0, -1)
  model.diagnostics_refresh = nil
  return true
end

M.error_namespace = error_namespace
M.namespace = namespace

return M

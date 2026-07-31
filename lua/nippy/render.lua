local cells = require("nippy.cells")
local highlights = require("nippy.highlights")

local M = {}

local valid_kinds = {
  error = true,
  hint = true,
  info = true,
  stale = true,
  warn = true,
}

local overflow_values = {
  scroll = "scroll",
  truncate = "trunc",
}

local state_labels = {
  error = "error",
  interrupted = "interrupted",
  running = "running",
  ["stale-local"] = "edited",
  ["stale-session"] = "previous session",
  ["stale-upstream"] = "upstream changed",
}

local state_kinds = {
  error = "error",
  interrupted = "warn",
  running = "stale",
  ["stale-local"] = "stale",
  ["stale-session"] = "stale",
  ["stale-upstream"] = "stale",
}

local function display_width(text)
  return vim.fn.strdisplaywidth(text)
end

local function truncate(text, width)
  if display_width(text) <= width then
    return text
  end
  if width <= 0 then
    return ""
  end
  if width == 1 then
    return "…"
  end

  local result = ""
  local available = width - 1
  local characters = vim.fn.strchars(text)
  for index = 0, characters - 1 do
    local character = vim.fn.strcharpart(text, index, 1)
    if display_width(result .. character) > available then
      break
    end
    result = result .. character
  end

  return result .. "…"
end

local function prepare_rows(rows, output)
  local prepared = {}
  local count = math.min(#rows, output.max_inline_lines)
  for index = 1, count do
    local row = rows[index]
    if type(row) ~= "table" or type(row.text) ~= "string" then
      error("render rows must contain string text fields", 3)
    end
    if not valid_kinds[row.kind] then
      error("render row kind is invalid", 3)
    end
    prepared[index] = {
      kind = row.kind,
      text = row.text,
    }
  end

  if #rows > output.max_inline_lines then
    local hidden = #rows - output.max_inline_lines + 1
    prepared[output.max_inline_lines] = {
      kind = "hint",
      text = string.format(
        "… output truncated (%d more lines) — :NippyOpenOutput",
        hidden
      ),
    }
  end

  return prepared
end

function M.build(rows, output, window_width)
  vim.validate({
    output = { output, "table" },
    rows = { rows, "table" },
    window_width = { window_width, "number" },
  })

  local prefix = output.left_bar ~= "" and output.left_bar .. " " or ""
  local prefix_width = display_width(prefix)
  local configured_width = output.max_line_width == "window" and window_width
    or output.max_line_width
  local body_width = math.max(0, configured_width - prefix_width)
  local prepared = prepare_rows(rows, output)
  local widest = 0

  for _, row in ipairs(prepared) do
    row.text = truncate(row.text, body_width)
    widest = math.max(widest, display_width(row.text))
  end

  local target_width = widest
  if output.pad_background then
    target_width = math.min(body_width, widest + output.pad_extra)
  end

  local virtual_lines = {}
  for _, row in ipairs(prepared) do
    local group_name = assert(highlights.group(row.kind))
    local padding = ""
    if output.pad_background then
      padding = string.rep(" ", target_width - display_width(row.text))
    end

    local chunks = {}
    if prefix ~= "" then
      table.insert(chunks, { prefix, group_name })
    end
    table.insert(chunks, { row.text .. padding, group_name })
    table.insert(virtual_lines, chunks)
  end

  return virtual_lines
end

local function window_width(bufnr)
  local windows = vim.fn.win_findbuf(bufnr)
  if #windows > 0 then
    return vim.api.nvim_win_get_width(windows[1])
  end

  return vim.o.columns
end

local function anchor(bufnr, cell)
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  if cell.end_row < line_count then
    return cell.end_row, 0, true, false
  end

  local row = math.max(0, cell.end_row - 1)
  local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1]
  return row, #(line or ""), false, true
end

local function presented_rows(rows, status)
  local presented = vim.deepcopy(rows)
  local label = state_labels[status]
  if not label then
    return presented
  end

  if presented[1] then
    presented[1].text = presented[1].text .. " (" .. label .. ")"
  end
  local kind = state_kinds[status]
  for _, row in ipairs(presented) do
    row.kind = kind or row.kind
  end
  return presented
end

local function set_output_mark(bufnr, record, row, column, options)
  if record.output_mark then
    options.id = record.output_mark
  end

  local success, mark = pcall(
    vim.api.nvim_buf_set_extmark,
    bufnr,
    cells.namespace,
    row,
    column,
    options
  )
  if not success and options.id then
    options.id = nil
    success, mark = pcall(
      vim.api.nvim_buf_set_extmark,
      bufnr,
      cells.namespace,
      row,
      column,
      options
    )
  end
  if not success then
    return nil, mark
  end

  record.output_mark = mark
  return mark
end

local function set_presented(bufnr, cell, rows, output)
  local model = cells.get(bufnr)
  if not model or not model.rendering[cell.id] then
    return nil, "cell does not belong to the attached buffer"
  end

  local record = model.rendering[cell.id]
  local virtual_lines = M.build(rows, output, window_width(bufnr))
  local row, column, above, gravity = anchor(bufnr, cell)
  local options = {
    right_gravity = gravity,
    strict = false,
    virt_lines = virtual_lines,
    virt_lines_above = above,
    virt_lines_leftcol = output.leftcol,
    virt_lines_overflow = overflow_values[output.overflow],
  }

  local mark, err = set_output_mark(bufnr, record, row, column, options)
  if not mark then
    return nil, err
  end

  record.rows = vim.deepcopy(rows)
  record.output = vim.deepcopy(output)
  model.render_refresh = M.refresh_all
  return mark
end

function M.set(bufnr, cell, rows, output)
  local model = cells.get(bufnr)
  if not model or not model.rendering[cell.id] then
    return nil, "cell does not belong to the attached buffer"
  end

  local record = model.rendering[cell.id]
  record.source_rows = vim.deepcopy(rows)
  local status = model.states[cell.id].status
  return set_presented(
    bufnr,
    cell,
    presented_rows(record.source_rows, status),
    output
  )
end

function M.refresh_all(bufnr)
  local model = cells.get(bufnr)
  if not model then
    return false
  end

  for _, cell in ipairs(model.cells) do
    local record = model.rendering[cell.id]
    if record and record.output_mark and record.source_rows then
      local status = model.states[cell.id].status
      set_presented(
        bufnr,
        cell,
        presented_rows(record.source_rows, status),
        record.output
      )
    end
  end
  return true
end

function M.mark_stale(bufnr, cell)
  local model = cells.get(bufnr)
  if not model or not model.rendering[cell.id] then
    return false
  end

  local record = model.rendering[cell.id]
  if not record.source_rows or not record.output then
    return false
  end

  local status = model.states[cell.id].status
  return set_presented(
    bufnr,
    cell,
    presented_rows(record.source_rows, status),
    record.output
  ) ~= nil
end

function M.clear(bufnr, cell)
  local model = cells.get(bufnr)
  if not model or not model.rendering[cell.id] then
    return false
  end

  local record = model.rendering[cell.id]
  if record.output_mark then
    vim.api.nvim_buf_del_extmark(bufnr, cells.namespace, record.output_mark)
    record.output_mark = nil
  end
  record.output = nil
  record.rows = nil
  record.source_rows = nil
  return true
end

function M.clear_all(bufnr)
  local model = cells.get(bufnr)
  if not model then
    return false
  end

  for _, cell in ipairs(model.cells) do
    M.clear(bufnr, cell)
  end
  return true
end

return M

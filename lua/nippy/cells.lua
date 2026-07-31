local state = require("nippy.state")

local M = {}

local namespace = vim.api.nvim_create_namespace("nippy-cells")
local buffers = {}

local function marker_at(line, pattern)
  local start_column, end_column = line:find(pattern)
  if start_column ~= 1 then
    return nil
  end

  local suffix = line:sub(end_column + 1):match("^%s*(.-)%s*$")
  if suffix == "" then
    return {
      label = nil,
    }
  end

  local label = suffix:match("^%[(.-)%]$")
  if label == nil then
    return nil
  end

  label = label:match("^%s*(.-)%s*$")
  return {
    label = label ~= "" and label or nil,
  }
end

local function descriptor(marker_row, end_row, label)
  local explicit = marker_row ~= nil
  local start_row = marker_row or 0

  return {
    explicit = explicit,
    marker_row = marker_row,
    start_row = start_row,
    source_start_row = explicit and start_row + 1 or start_row,
    end_row = end_row,
    label = label,
  }
end

function M.parse(lines, pattern)
  vim.validate({
    lines = { lines, "table" },
    pattern = { pattern, "string" },
  })

  local markers = {}
  for index, line in ipairs(lines) do
    if type(line) ~= "string" then
      error("lines must contain only strings", 2)
    end

    local marker = marker_at(line, pattern)
    if marker then
      marker.row = index - 1
      table.insert(markers, marker)
    end
  end

  if #markers == 0 then
    return {
      descriptor(nil, #lines, nil),
    }
  end

  local cells = {}
  if markers[1].row > 0 then
    table.insert(cells, descriptor(nil, markers[1].row, nil))
  end

  for index, marker in ipairs(markers) do
    local following = markers[index + 1]
    local end_row = following and following.row or #lines
    table.insert(cells, descriptor(marker.row, end_row, marker.label))
  end

  return cells
end

local function get_lines(bufnr)
  return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
end

local function mark_position(bufnr, mark)
  local position =
    vim.api.nvim_buf_get_extmark_by_id(bufnr, namespace, mark, {})
  if #position == 0 then
    return nil
  end

  return position[1]
end

local function identity_key(cell)
  local kind = cell.explicit and "explicit:" or "implicit:"
  return kind .. cell.start_row
end

local function delete_marks(bufnr, cell)
  vim.api.nvim_buf_del_extmark(bufnr, namespace, cell.start_mark)
  vim.api.nvim_buf_del_extmark(bufnr, namespace, cell.end_mark)
end

local function set_marks(bufnr, cell)
  cell.start_mark =
    vim.api.nvim_buf_set_extmark(bufnr, namespace, cell.start_row, 0, {
      id = cell.start_mark,
      right_gravity = true,
      strict = false,
    })
  cell.end_mark =
    vim.api.nvim_buf_set_extmark(bufnr, namespace, cell.end_row, 0, {
      id = cell.end_mark,
      right_gravity = false,
      strict = false,
    })
end

local function next_id(model)
  local id = string.format("nippy-%d-%d", model.bufnr, model.next_id)
  model.next_id = model.next_id + 1
  return id
end

local function new_cell(model, parsed)
  local cell = vim.deepcopy(parsed)
  cell.id = next_id(model)
  set_marks(model.bufnr, cell)
  model.states[cell.id] = state.new()
  model.rendering[cell.id] = {
    output_mark = nil,
  }
  return cell
end

local function update_cell(model, cell, parsed)
  for key, value in pairs(parsed) do
    cell[key] = value
  end
  if parsed.label == nil then
    cell.label = nil
  end
  if parsed.marker_row == nil then
    cell.marker_row = nil
  end
  set_marks(model.bufnr, cell)
  return cell
end

function M.refresh(bufnr)
  local model = buffers[bufnr]
  if not model then
    return nil, "buffer is not attached"
  end
  if model.refreshing then
    return model
  end

  model.refreshing = true
  local parsed = M.parse(get_lines(bufnr), model.config.cells.marker)
  local available = {}

  for _, cell in ipairs(model.cells) do
    local row = mark_position(bufnr, cell.start_mark)
    if row ~= nil then
      local kind = cell.explicit and "explicit:" or "implicit:"
      available[kind .. row] = cell
    end
  end

  local retained = {}
  local cells = {}
  for _, item in ipairs(parsed) do
    local old = available[identity_key(item)]
    if old then
      retained[old.id] = true
      table.insert(cells, update_cell(model, old, item))
    else
      table.insert(cells, new_cell(model, item))
    end
  end

  for _, old in ipairs(model.cells) do
    if not retained[old.id] then
      delete_marks(bufnr, old)
      local rendering = model.rendering[old.id]
      if rendering and rendering.output_mark then
        vim.api.nvim_buf_del_extmark(bufnr, namespace, rendering.output_mark)
      end
      if model.output_remove then
        model.output_remove(model, old.id)
      end
      model.states[old.id] = nil
      model.rendering[old.id] = nil
    end
  end

  model.cells = cells
  model.refreshing = false
  if model.hashes_initialized then
    state.schedule(model)
  else
    state.refresh(model)
  end
  if model.render_refresh then
    model.render_refresh(bufnr)
  end
  if model.diagnostics_refresh then
    model.diagnostics_refresh(model)
  end
  return model
end

local function detach_artifacts(model)
  if model.output_detach then
    model.output_detach(model)
  end
  if model.diagnostics_refresh then
    pcall(require("nippy.diagnostics").detach, model)
  end
end

function M.attach(bufnr, config)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if buffers[bufnr] then
    return buffers[bufnr]
  end
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return nil, "invalid buffer"
  end

  local model = {
    bufnr = bufnr,
    cells = {},
    config = config,
    next_id = 1,
    output_revision = 0,
    outputs = {},
    refreshing = false,
    rendering = {},
    retained_output_bytes = 0,
    session_active = false,
    session_epoch = 0,
    state_generation = 0,
    states = {},
  }
  buffers[bufnr] = model

  vim.api.nvim_buf_attach(bufnr, false, {
    on_detach = function()
      if buffers[bufnr] == model then
        detach_artifacts(model)
        state.detach(model)
        buffers[bufnr] = nil
      end
    end,
    on_lines = function()
      if buffers[bufnr] ~= model then
        return true
      end
      M.refresh(bufnr)
      return false
    end,
  })

  return M.refresh(bufnr)
end

function M.detach(bufnr)
  local model = buffers[bufnr]
  if not model then
    return false
  end

  for _, cell in ipairs(model.cells) do
    delete_marks(bufnr, cell)
  end
  detach_artifacts(model)
  state.detach(model)
  buffers[bufnr] = nil
  return true
end

function M.get(bufnr)
  return buffers[bufnr]
end

function M.at_row(bufnr, row)
  local model = buffers[bufnr]
  if not model then
    return nil
  end

  for _, cell in ipairs(model.cells) do
    if row >= cell.start_row and row < cell.end_row then
      return cell
    end
  end

  return nil
end

function M.source(bufnr, cell)
  local lines = vim.api.nvim_buf_get_lines(
    bufnr,
    cell.source_start_row,
    cell.end_row,
    false
  )
  return table.concat(lines, "\n")
end

M.namespace = namespace

return M

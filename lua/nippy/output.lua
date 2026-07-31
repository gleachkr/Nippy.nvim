local cells = require("nippy.cells")

local M = {}

local section_kinds = {
  result = "info",
  stderr = "warn",
  stdout = "info",
  traceback = "error",
}

local function find_cell(model, cell_id)
  for _, cell in ipairs(model.cells) do
    if cell.id == cell_id then
      return cell
    end
  end
  return nil
end

local function utf8_prefix(text, maximum)
  if maximum <= 0 then
    return ""
  end
  if #text <= maximum then
    return text
  end

  local last = maximum
  while last > 0 do
    local byte = text:byte(last + 1)
    if not byte or byte < 0x80 or byte >= 0xC0 then
      break
    end
    last = last - 1
  end
  return text:sub(1, last)
end

local function bounded(text, maximum, label)
  if #text <= maximum then
    return text, false
  end

  local marker = "\n… " .. label
  if #marker >= maximum then
    return utf8_prefix(marker:sub(2), maximum), true
  end
  return utf8_prefix(text, maximum - #marker) .. marker, true
end

local function split_lines(text)
  local lines = vim.split(text, "\n", { plain = true })
  if text:sub(-1) == "\n" then
    table.remove(lines)
  end
  return lines
end

local function ensure_model(model)
  model.outputs = model.outputs or {}
  model.retained_output_bytes = model.retained_output_bytes or 0
  model.output_revision = model.output_revision or 0
  model.output_remove = M.remove
  model.output_detach = M.detach
end

local function release(model, cell_id)
  local record = model.outputs[cell_id]
  if not record then
    return nil
  end

  model.retained_output_bytes =
    math.max(0, model.retained_output_bytes - record.bytes)
  model.outputs[cell_id] = nil
  return record
end

local function wipe_scratch(model, cell_id)
  local scratch = model.output_scratch
  if not scratch or (cell_id and scratch.cell_id ~= cell_id) then
    return
  end
  if vim.api.nvim_buf_is_valid(scratch.bufnr) then
    pcall(vim.api.nvim_buf_delete, scratch.bufnr, { force = true })
  end
  model.output_scratch = nil
end

function M.remove(model, cell_id)
  ensure_model(model)
  local removed = release(model, cell_id)
  wipe_scratch(model, cell_id)
  return removed ~= nil
end

local function evict_for(model, cell_id, wanted, retained_limit)
  if model.retained_output_bytes + wanted <= retained_limit then
    return
  end

  local candidates = {}
  for id, record in pairs(model.outputs) do
    if id ~= cell_id and record.bytes > 0 then
      table.insert(candidates, {
        cell_id = id,
        revision = record.revision,
      })
    end
  end
  table.sort(candidates, function(left, right)
    return left.revision < right.revision
  end)

  for _, candidate in ipairs(candidates) do
    if model.retained_output_bytes + wanted <= retained_limit then
      break
    end
    local cell = find_cell(model, candidate.cell_id)
    release(model, candidate.cell_id)
    wipe_scratch(model, candidate.cell_id)
    if cell then
      require("nippy.render").set(model.bufnr, cell, {
        {
          kind = "warn",
          text = "Output discarded at retained-buffer limit",
        },
      }, model.config.output)
    end
  end
end

local function begin_record(model, job)
  ensure_model(model)
  if job.output_record then
    return job.output_record
  end

  release(model, job.cell_id)
  model.output_revision = model.output_revision + 1
  local record = {
    bytes = 0,
    cell_id = job.cell_id,
    items = {},
    revision = model.output_revision,
    truncated = false,
  }
  model.outputs[job.cell_id] = record
  job.output_record = record
  return record
end

local function normalize(event, traceback_limit)
  if event.event == "stream" then
    return {
      kind = section_kinds[event.name],
      section = event.name,
      text = event.text,
    }
  end

  if event.event == "display" then
    local text = event.data["text/plain"]
    if type(text) ~= "string" then
      return nil
    end
    return {
      kind = "info",
      section = "result",
      text = text,
    }
  end

  if event.event == "error" then
    local text = event.traceback_text
    if text == "" then
      text = event.exception_type .. ": " .. event.message
    end
    text = bounded(text, traceback_limit, "traceback truncated")
    return {
      kind = "error",
      section = "traceback",
      text = text,
    }
  end

  return nil
end

local function add_marker(model, record, maximum)
  if record.truncated then
    return false
  end
  record.truncated = true

  local marker = string.format(
    "… output truncated after %d bytes — :NippyOpenOutput",
    maximum
  )
  marker = utf8_prefix(marker, maximum)
  while #record.items > 0 and record.bytes + #marker > maximum do
    local item = record.items[#record.items]
    local excess = record.bytes + #marker - maximum
    if #item.text <= excess then
      record.bytes = record.bytes - #item.text
      model.retained_output_bytes = model.retained_output_bytes - #item.text
      table.remove(record.items)
    else
      item.text = utf8_prefix(item.text, #item.text - excess)
      record.bytes = record.bytes - excess
      model.retained_output_bytes = model.retained_output_bytes - excess
    end
  end

  local available = maximum - record.bytes
  marker = utf8_prefix(marker, available)
  if marker ~= "" then
    table.insert(record.items, {
      kind = "warn",
      section = "limit",
      text = marker,
    })
    record.bytes = record.bytes + #marker
    model.retained_output_bytes = model.retained_output_bytes + #marker
  end
  return true
end

function M.accept(model, job, event)
  local limits = model.config.limits
  local item = normalize(event, limits.max_traceback_bytes)
  if not item or item.text == "" then
    return false
  end

  local event_truncated
  item.text, event_truncated =
    bounded(item.text, limits.max_event_bytes, "event truncated")

  local record = begin_record(model, job)
  local maximum = math.min(limits.max_cell_bytes, limits.max_retained_bytes)
  evict_for(model, job.cell_id, #item.text, limits.max_retained_bytes)
  local global_available = limits.max_retained_bytes
    - model.retained_output_bytes
  local cell_available = maximum - record.bytes
  local available = math.min(global_available, cell_available)

  if available <= 0 then
    local changed = add_marker(model, record, maximum)
    M.refresh_scratch(model, job.cell_id)
    return changed
  end

  local cell_truncated
  item.text, cell_truncated = bounded(
    item.text,
    available,
    string.format("output truncated after %d bytes", maximum)
  )
  table.insert(record.items, item)
  record.bytes = record.bytes + #item.text
  model.retained_output_bytes = model.retained_output_bytes + #item.text

  if event_truncated or cell_truncated then
    record.truncated = true
  end
  M.refresh_scratch(model, job.cell_id)
  return true
end

function M.finish_empty(model, job)
  ensure_model(model)
  if job.output_record then
    return job.output_record
  end

  release(model, job.cell_id)
  model.output_revision = model.output_revision + 1
  local record = {
    bytes = 0,
    cell_id = job.cell_id,
    items = {},
    revision = model.output_revision,
    truncated = false,
  }
  model.outputs[job.cell_id] = record
  job.output_record = record
  M.refresh_scratch(model, job.cell_id)
  return record
end

function M.rows(record, execution_count)
  local rows = {}
  local previous_section

  for _, item in ipairs(record and record.items or {}) do
    if item.section == "result" then
      local count = execution_count and tostring(execution_count) or " "
      table.insert(rows, {
        kind = item.kind,
        text = string.format("Out [%s]:", count),
      })
    elseif item.section ~= "limit" and item.section ~= previous_section then
      table.insert(rows, {
        kind = item.kind,
        text = item.section == "traceback" and "Traceback" or item.section,
      })
    end

    for _, line in ipairs(split_lines(item.text)) do
      table.insert(rows, {
        kind = item.kind,
        text = line,
      })
    end
    previous_section = item.section
  end

  return rows
end

function M.scratch_lines(record)
  local lines = {}
  for _, item in ipairs(record and record.items or {}) do
    local heading = item.section
    if heading == "limit" then
      table.insert(lines, item.text)
    else
      table.insert(lines, heading)
      vim.list_extend(lines, split_lines(item.text))
    end
    table.insert(lines, "")
  end
  if #lines > 0 then
    table.remove(lines)
  end
  return lines
end

local function set_scratch_lines(bufnr, lines)
  vim.bo[bufnr].modifiable = true
  vim.bo[bufnr].readonly = false
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].readonly = true
  vim.bo[bufnr].modified = false
end

function M.refresh_scratch(model, cell_id)
  local scratch = model.output_scratch
  if
    not scratch
    or scratch.cell_id ~= cell_id
    or not vim.api.nvim_buf_is_valid(scratch.bufnr)
  then
    return false
  end

  local record = model.outputs and model.outputs[cell_id]
  set_scratch_lines(scratch.bufnr, M.scratch_lines(record))
  return true
end

function M.open(bufnr, cell_id)
  local model = cells.get(bufnr)
  if not model then
    return nil, "buffer is not attached"
  end
  ensure_model(model)

  local record = model.outputs[cell_id]
  if not record or #record.items == 0 then
    return nil, "cell has no retained output"
  end

  wipe_scratch(model)
  local scratch = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(
    scratch,
    string.format("nippy://output/%d/%s", bufnr, cell_id)
  )
  vim.bo[scratch].buftype = "nofile"
  vim.bo[scratch].bufhidden = "wipe"
  vim.bo[scratch].swapfile = false
  vim.bo[scratch].filetype = "nippy-output"
  set_scratch_lines(scratch, M.scratch_lines(record))
  vim.keymap.set("n", "q", "<Cmd>close<CR>", {
    buffer = scratch,
    silent = true,
  })

  vim.cmd("botright split")
  vim.api.nvim_win_set_buf(0, scratch)
  model.output_scratch = {
    bufnr = scratch,
    cell_id = cell_id,
  }
  return scratch
end

function M.clear(model, cell_id)
  if not model then
    return false
  end
  return M.remove(model, cell_id)
end

function M.clear_all(model)
  if not model then
    return false
  end
  ensure_model(model)

  for cell_id in pairs(vim.deepcopy(model.outputs)) do
    release(model, cell_id)
  end
  wipe_scratch(model)
  return true
end

function M.detach(model)
  if not model then
    return false
  end
  M.clear_all(model)
  model.output_remove = nil
  model.output_detach = nil
  return true
end

return M

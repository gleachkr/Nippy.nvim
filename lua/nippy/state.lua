local M = {}

local stale_reasons = {
  ["stale-local"] = "edited",
  ["stale-session"] = "previous session",
  ["stale-upstream"] = "upstream changed",
}

local function source(bufnr, cell)
  local lines = vim.api.nvim_buf_get_lines(
    bufnr,
    cell.source_start_row,
    cell.end_row,
    false
  )
  return table.concat(lines, "\n")
end

local function update_status(record, model, force)
  if record.status == "running" and not force then
    return "running", nil
  end
  if not record.source_hash then
    return "unrun", nil
  end
  if
    not model.session_active
    or record.session_epoch ~= model.session_epoch
  then
    return "stale-session", stale_reasons["stale-session"]
  end
  if record.source_hash ~= record.current_source_hash then
    return "stale-local", stale_reasons["stale-local"]
  end
  if record.prefix_hash ~= record.current_prefix_hash then
    return "stale-upstream", stale_reasons["stale-upstream"]
  end
  return record.outcome or "fresh", nil
end

local function set_status(record, model, force)
  local status, reason = update_status(record, model, force)
  local changed = record.status ~= status or record.stale_reason ~= reason
  record.status = status
  record.stale_reason = reason
  return changed
end

local function refresh_rendering(model, changed)
  if changed and model.render_refresh then
    model.render_refresh(model.bufnr)
  end
end

function M.new()
  return {
    diagnostics = {},
    execution_count = nil,
    status = "unrun",
  }
end

function M.normalize_source(value)
  vim.validate({ value = { value, "string" } })
  return value:gsub("\r\n", "\n"):gsub("\r", "\n")
end

function M.hash_source(value)
  local normalized = M.normalize_source(value)
  return vim.fn.sha256(normalized)
end

function M.evaluate(record, model, force)
  vim.validate({
    model = { model, "table" },
    record = { record, "table" },
  })
  return update_status(record, model, force == true)
end

function M.refresh(model)
  local previous_prefix
  local changed = false

  for _, cell in ipairs(model.cells) do
    local record = model.states[cell.id]
    local cell_hash = M.hash_source(source(model.bufnr, cell))
    local prefix_input = cell_hash
    if previous_prefix then
      prefix_input = previous_prefix .. cell_hash
    end
    local prefix_hash = vim.fn.sha256(prefix_input)

    record.current_source_hash = cell_hash
    record.current_prefix_hash = prefix_hash
    previous_prefix = prefix_hash
    changed = set_status(record, model, false) or changed
  end

  model.hashes_initialized = true
  refresh_rendering(model, changed)
  return changed
end

function M.flush(model)
  model.state_generation = (model.state_generation or 0) + 1
  return M.refresh(model)
end

function M.schedule(model)
  model.state_generation = (model.state_generation or 0) + 1
  local generation = model.state_generation
  local delay = model.config.stale.debounce_ms

  if delay == 0 then
    return M.refresh(model)
  end

  vim.defer_fn(function()
    if model.detached or model.state_generation ~= generation then
      return
    end
    M.refresh(model)
  end, delay)
  return true
end

function M.mark_running(model, cell_id)
  local record = model.states[cell_id]
  if not record then
    return false
  end

  record.status = "running"
  record.stale_reason = nil
  return true
end

function M.cancel_execution(model, cell_id)
  local record = model.states[cell_id]
  if not record then
    return false
  end

  record.request_id = nil
  local changed = set_status(record, model, true)
  refresh_rendering(model, changed)
  return true
end

function M.complete(model, cell_id, snapshot, event)
  local record = model.states[cell_id]
  if not record then
    return false
  end

  record.execution_count = event.execution_count ~= vim.NIL
      and event.execution_count
    or nil
  record.last_request_id = snapshot.request_id
  record.request_id = nil
  record.source_hash = snapshot.source_hash
  record.prefix_hash = snapshot.prefix_hash
  record.session_epoch = model.session_epoch
  record.outcome = event.status == "ok" and "fresh" or event.status
  record.status = record.outcome
  record.stale_reason = nil
  M.refresh(model)
  return true
end

function M.begin_session(model)
  model.session_epoch = (model.session_epoch or 0) + 1
  model.session_active = true
  M.refresh(model)
  return model.session_epoch
end

function M.end_session(model)
  model.session_active = false
  local changed = false
  for _, record in pairs(model.states) do
    changed = set_status(record, model, true) or changed
  end
  refresh_rendering(model, changed)
  return changed
end

function M.detach(model)
  model.detached = true
  model.state_generation = (model.state_generation or 0) + 1
end

return M

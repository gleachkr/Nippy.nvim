local cells = require("nippy.cells")
local diagnostics = require("nippy.diagnostics")
local output = require("nippy.output")
local render = require("nippy.render")
local request = require("nippy.request")
local session = require("nippy.session")
local state = require("nippy.state")

local M = {}

local queues = {}
local output_render_interval_ms = 32
local running_stale_delay_ms = 500

local function notify(message, level)
  vim.notify("nippy: " .. message, level or vim.log.levels.ERROR)
end

local function find_cell(model, cell_id)
  for _, cell in ipairs(model.cells) do
    if cell.id == cell_id then
      return cell
    end
  end
  return nil
end

local function snapshot(bufnr, cell, model)
  local filename = vim.api.nvim_buf_get_name(bufnr)
  if filename == "" then
    filename = string.format("<nippy-buffer-%d>", bufnr)
  end

  local code = cells.source(bufnr, cell)
  return {
    bufnr = bufnr,
    cell_id = cell.id,
    code = code,
    filename = filename,
    start_line = cell.source_start_row + 1,
    prefix_hash = model.states[cell.id].current_prefix_hash,
    source_hash = state.hash_source(code),
  }
end

local function current_job(queue, job)
  return queues[job.bufnr] == queue and queue.active == job
end

local function update_rendering(job, execution_count)
  local model = cells.get(job.bufnr)
  if not model then
    return false
  end
  local cell = find_cell(model, job.cell_id)
  if not cell then
    return false
  end

  local record = job.output_record or model.outputs[job.cell_id]
  local rows = output.rows(record, execution_count)
  if #rows == 0 then
    render.clear(job.bufnr, cell)
    return true
  end
  return render.set(job.bufnr, cell, rows, model.config.output) ~= nil
end

local function schedule_output_render(queue, job)
  if job.output_render_scheduled then
    return
  end

  job.output_render_scheduled = true
  vim.defer_fn(function()
    job.output_render_scheduled = false
    if current_job(queue, job) then
      update_rendering(job, nil)
    end
  end, output_render_interval_ms)
end

local function mark_running(queue, job)
  local model = cells.get(job.bufnr)
  if not model then
    return
  end
  local cell = find_cell(model, job.cell_id)
  if not cell then
    return
  end

  state.mark_running(model, job.cell_id)
  diagnostics.clear(model, job.cell_id)
  if not model.rendering[job.cell_id].rows then
    return
  end

  vim.defer_fn(function()
    if not current_job(queue, job) then
      return
    end
    local current = cells.get(job.bufnr)
    if not current or not current.states[job.cell_id] then
      return
    end
    if current.states[job.cell_id].status ~= "running" then
      return
    end
    local current_cell = find_cell(current, job.cell_id)
    if current_cell then
      render.mark_stale(job.bufnr, current_cell)
    end
  end, running_stale_delay_ms)
end

local function finish_job(queue, job, event)
  local model = cells.get(job.bufnr)
  if model and model.states[job.cell_id] then
    output.finish_empty(model, job)
    state.complete(model, job.cell_id, job, event)
    local record_state = model.states[job.cell_id]
    update_rendering(job, record_state.execution_count)
    if event.status == "interrupted" then
      local cell = find_cell(model, job.cell_id)
      local record = model.rendering[job.cell_id]
      if cell and not record.rows then
        render.set(job.bufnr, cell, {
          { kind = "warn", text = "Execution" },
        }, model.config.output)
      end
    end
  end

  queue.active = nil
end

local function abandon(queue, job, message)
  if not current_job(queue, job) then
    return
  end

  local model = cells.get(job.bufnr)
  if model and model.states[job.cell_id] then
    state.cancel_execution(model, job.cell_id)
  end

  queue.active = nil
  queue.jobs = {}
  queues[job.bufnr] = nil
  notify(message)
end

local start_next

local function on_event(queue, job, event, err)
  if not current_job(queue, job) then
    return
  end
  if err then
    abandon(queue, job, err)
    return
  end
  if event.request_id ~= job.request_id then
    abandon(queue, job, "execution event has the wrong request ID")
    return
  end

  if event.event == "started" then
    job.started = true
    if job.interrupt_pending then
      job.interrupt_pending = nil
      local interrupted, interrupt_err = session.interrupt(job.bufnr)
      if not interrupted then
        notify(interrupt_err)
      end
    end
    return
  end
  if event.event == "complete" then
    finish_job(queue, job, event)
    start_next(queue)
    return
  end

  local model = cells.get(job.bufnr)
  if not model then
    return
  end
  if event.event == "error" then
    diagnostics.set_error(model, job, event)
  end
  if output.accept(model, job, event) then
    schedule_output_render(queue, job)
  end
end

start_next = function(queue)
  if queues[queue.bufnr] ~= queue or queue.active then
    return
  end

  local job = table.remove(queue.jobs, 1)
  if not job then
    queues[queue.bufnr] = nil
    return
  end

  queue.active = job
  mark_running(queue, job)
  local model = cells.get(queue.bufnr)
  if not model then
    abandon(queue, job, "buffer is not attached")
    return
  end
  local protocol_request = request.extend_rendering_hints({
    op = "execute",
    cell_id = job.cell_id,
    code = job.code,
    filename = job.filename,
    start_line = job.start_line,
    store_history = true,
  }, queue.bufnr, model.config)
  local request_id, err = session.request(
    queue.bufnr,
    protocol_request,
    function(event, callback_err)
      on_event(queue, job, event, callback_err)
    end
  )
  if not request_id then
    abandon(queue, job, err)
    return
  end

  job.request_id = request_id
  model = cells.get(queue.bufnr)
  if model and model.states[job.cell_id] then
    model.states[job.cell_id].request_id = request_id
  end
end

local function enqueue(bufnr, jobs)
  if #jobs == 0 then
    return true
  end

  local queue = queues[bufnr]
  if not queue then
    queue = {
      active = nil,
      bufnr = bufnr,
      jobs = {},
    }
    queues[bufnr] = queue
  end

  vim.list_extend(queue.jobs, jobs)
  start_next(queue)
  return true
end

local function model_for(bufnr)
  local model = cells.get(bufnr)
  if not model then
    return nil, "buffer is not attached"
  end
  return model
end

local function snapshots(bufnr, model, selected)
  state.flush(model)
  local jobs = {}
  for _, cell in ipairs(selected) do
    table.insert(jobs, snapshot(bufnr, cell, model))
  end
  return jobs
end

function M.run_cell(bufnr, row)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  row = row or vim.api.nvim_win_get_cursor(0)[1] - 1
  local model, err = model_for(bufnr)
  if not model then
    return nil, err
  end
  local cell = cells.at_row(bufnr, row)
  if not cell then
    return nil, "no cell at row"
  end

  return enqueue(bufnr, snapshots(bufnr, model, { cell }))
end

function M.run_cell_advance(bufnr, row, winid)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  row = row or vim.api.nvim_win_get_cursor(0)[1] - 1
  winid = winid or vim.api.nvim_get_current_win()
  local model, err = model_for(bufnr)
  if not model then
    return nil, err
  end
  local cell = cells.at_row(bufnr, row)
  if not cell then
    return nil, "no cell at row"
  end

  local next_cell
  for index, candidate in ipairs(model.cells) do
    if candidate.id == cell.id then
      next_cell = model.cells[index + 1]
      break
    end
  end

  local queued, queue_err = enqueue(bufnr, snapshots(bufnr, model, { cell }))
  if not queued then
    return nil, queue_err
  end
  if
    next_cell
    and vim.api.nvim_win_is_valid(winid)
    and vim.api.nvim_win_get_buf(winid) == bufnr
  then
    local target = next_cell.source_start_row
    if target >= next_cell.end_row then
      target = next_cell.start_row
    end
    vim.api.nvim_win_set_cursor(winid, { target + 1, 0 })
  end
  return true
end

function M.run_above(bufnr, row)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  row = row or vim.api.nvim_win_get_cursor(0)[1] - 1
  local model, err = model_for(bufnr)
  if not model then
    return nil, err
  end
  local cell = cells.at_row(bufnr, row)
  if not cell then
    return nil, "no cell at row"
  end

  local selected = {}
  for _, candidate in ipairs(model.cells) do
    if candidate.id == cell.id then
      break
    end
    table.insert(selected, candidate)
  end
  return enqueue(bufnr, snapshots(bufnr, model, selected))
end

function M.run_all(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local model, err = model_for(bufnr)
  if not model then
    return nil, err
  end
  return enqueue(bufnr, snapshots(bufnr, model, model.cells))
end

function M.cancel(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local queue = queues[bufnr]
  if not queue then
    return false
  end

  if queue.active then
    local model = cells.get(bufnr)
    local job = queue.active
    if model and model.states[job.cell_id] then
      state.cancel_execution(model, job.cell_id)
    end
  end

  queue.jobs = {}
  queue.active = nil
  queues[bufnr] = nil
  return true
end

function M.stop(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  M.cancel(bufnr)
  return session.stop(bufnr)
end

function M.restart(bufnr, callback)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  M.cancel(bufnr)
  return session.restart(bufnr, callback)
end

function M.restart_run_all(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local model, err = model_for(bufnr)
  if not model then
    return nil, err
  end
  local jobs = snapshots(bufnr, model, model.cells)
  M.cancel(bufnr)

  local restarted, restart_err = session.restart(
    bufnr,
    function(value, start_err)
      if not value then
        notify(start_err)
        return
      end
      if not cells.get(bufnr) then
        return
      end
      enqueue(bufnr, jobs)
    end
  )
  if not restarted then
    return nil, restart_err
  end
  return true
end

function M.interrupt(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local queue = queues[bufnr]
  if not queue or not queue.active then
    return nil, "no cell is running"
  end
  if not queue.active.started then
    queue.active.interrupt_pending = true
    return true
  end
  return session.interrupt(bufnr)
end

function M.get(bufnr)
  return queues[bufnr]
end

return M

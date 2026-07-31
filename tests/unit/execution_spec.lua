local cells = require("nippy.cells")
local config = require("nippy.config")
local diagnostics = require("nippy.diagnostics")
local execution = require("nippy.execution")
local highlights = require("nippy.highlights")
local nippy = require("nippy")
local render = require("nippy.render")
local session = require("nippy.session")
local state = require("nippy.state")

local cases = {}

local function make_buffer(lines)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(bufnr, vim.fn.tempname() .. ".py")
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  local options = assert(config.setup({
    output = { background = false },
  }))
  highlights.setup(options.output)
  local model = assert(cells.attach(bufnr, options))
  return bufnr, model
end

local function cleanup(bufnr)
  execution.cancel(bufnr)
  session.stop(bufnr)
  vim.wait(3000, function()
    return session.get(bufnr) == nil
  end)
  if vim.api.nvim_buf_is_valid(bufnr) then
    cells.detach(bufnr)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end
end

local function with_fake_session(callback)
  local previous_request = session.request
  local previous_restart = session.restart
  local previous_interrupt = session.interrupt
  local requests = {}
  local controls = { interrupts = 0 }
  local next_id = 1

  session.request = function(bufnr, request, event_callback)
    local model = cells.get(bufnr)
    if model and not model.session_active then
      state.begin_session(model)
    end
    local item = {
      bufnr = bufnr,
      callback = event_callback,
      id = next_id,
      request = vim.deepcopy(request),
    }
    next_id = next_id + 1
    table.insert(requests, item)
    return item.id
  end
  session.restart = function(bufnr, restart_callback)
    restart_callback({ bufnr = bufnr }, nil)
    return true
  end
  session.interrupt = function()
    controls.interrupts = controls.interrupts + 1
    return true
  end

  local passed, err = pcall(callback, requests, controls)
  session.request = previous_request
  session.restart = previous_restart
  session.interrupt = previous_interrupt
  assert(passed, err)
end

local function event(request, value)
  value.protocol = 1
  value.request_id = request.id
  request.callback(value, nil)
end

local function with_render_calls(callback)
  local previous = render.set
  local calls = {}
  render.set = function(...)
    table.insert(calls, { ... })
    return previous(...)
  end

  local passed, err = pcall(callback, calls)
  render.set = previous
  assert(passed, err)
end

function cases.test_run_all_skips_intermediate_display_renders()
  with_fake_session(function(requests)
    with_render_calls(function(calls)
      local bufnr, model = make_buffer({
        "# %%",
        "1 + 1",
        "# %%",
        "2 + 2",
      })
      assert(execution.run_all(bufnr))

      for index, value in ipairs({ "2", "4" }) do
        local request = requests[index]
        assert(request)
        event(request, {
          data = { ["text/plain"] = value },
          display_id = vim.NIL,
          event = "display",
          metadata = {},
          sequence = 1,
        })
        assert(#calls == index - 1)

        event(request, {
          event = "complete",
          execution_count = index,
          status = "ok",
        })
        assert(#calls == index)
        local cell = model.cells[index]
        local rows = model.rendering[cell.id].rows
        assert(rows[1].text == string.format("Out [%d]:", index))
      end

      assert(vim.wait(100, function()
        return false
      end) == false)
      assert(#calls == 2)
      cleanup(bufnr)
    end)
  end)
end

function cases.test_stream_output_still_renders_before_completion()
  with_fake_session(function(requests)
    with_render_calls(function(calls)
      local bufnr, model = make_buffer({ "print('ready')" })
      assert(execution.run_cell(bufnr, 0))
      event(requests[1], {
        event = "stream",
        name = "stdout",
        sequence = 1,
        text = "ready\n",
      })

      assert(vim.wait(200, function()
        return #calls == 1
      end))
      local cell = model.cells[1]
      assert(model.rendering[cell.id].rows[2].text == "ready")

      event(requests[1], {
        event = "complete",
        execution_count = 1,
        status = "ok",
      })
      assert(#calls == 2)
      cleanup(bufnr)
    end)
  end)
end

function cases.test_running_highlight_is_delayed_and_skipped_for_fast_cells()
  with_fake_session(function(requests)
    local bufnr, model = make_buffer({ "1 + 1" })
    local cell = model.cells[1]
    local rows = {
      { kind = "info", text = "Out [old]:" },
      { kind = "info", text = "2" },
    }
    assert(render.set(bufnr, cell, rows, model.config.output))

    local previous = render.mark_stale
    local stale_calls = 0
    render.mark_stale = function(...)
      stale_calls = stale_calls + 1
      return previous(...)
    end

    local passed, err = pcall(function()
      assert(execution.run_cell(bufnr, 0))
      assert(stale_calls == 0)
      event(requests[1], {
        event = "complete",
        execution_count = 1,
        status = "ok",
      })

      assert(render.set(bufnr, cell, rows, model.config.output))
      assert(execution.run_cell(bufnr, 0))
      assert(stale_calls == 0)
      assert(vim.wait(1000, function()
        return stale_calls == 1
      end))
      event(requests[2], {
        event = "complete",
        execution_count = 2,
        status = "ok",
      })
      assert(stale_calls == 1)
    end)

    render.mark_stale = previous
    cleanup(bufnr)
    assert(passed, err)
  end)
end

function cases.test_queue_is_ordered_and_uses_captured_source()
  with_fake_session(function(requests)
    local bufnr, model = make_buffer({
      "# %% [one]",
      "print('one')",
      "1 + 1",
      "# %% [two]",
      "value = 2",
      "value",
    })

    assert(execution.run_all(bufnr))
    assert(#requests == 1)
    assert(requests[1].request.cell_id == model.cells[1].id)
    assert(requests[1].request.code == "print('one')\n1 + 1")
    assert(requests[1].request.display_width > 0)
    assert(requests[1].request.display_height == 20)
    assert(requests[1].request.formatters.torch.mode == "auto")
    assert(model.states[model.cells[1].id].status == "running")
    assert(execution.get(bufnr).active.request_id == requests[1].id)

    vim.api.nvim_buf_set_lines(bufnr, 4, 6, false, {
      "value = 99",
      "value",
    })
    model = assert(cells.get(bufnr))

    event(requests[1], {
      event = "stream",
      name = "stdout",
      sequence = 1,
      text = "one\n",
    })
    event(requests[1], {
      data = { ["text/plain"] = "2" },
      display_id = vim.NIL,
      event = "display",
      metadata = {},
      sequence = 2,
    })
    event(requests[1], {
      event = "complete",
      execution_count = 1,
      status = "ok",
    })

    assert(#requests == 2)
    assert(requests[2].request.cell_id == model.cells[2].id)
    assert(requests[2].request.code == "value = 2\nvalue")
    assert(model.states[model.cells[1].id].status == "fresh")
    assert(model.states[model.cells[1].id].execution_count == 1)
    local rows = model.rendering[model.cells[1].id].rows
    assert(rows[1].text == "stdout")
    assert(rows[2].text == "one")
    assert(rows[3].text == "Out [1]:")
    assert(rows[4].text == "2")

    event(requests[2], {
      event = "complete",
      execution_count = 2,
      status = "ok",
    })
    assert(execution.get(bufnr) == nil)
    local second_state = model.states[model.cells[2].id]
    assert(second_state.status == "stale-local")
    assert(second_state.source_hash == state.hash_source("value = 2\nvalue"))
    assert(
      second_state.current_source_hash
        == state.hash_source("value = 99\nvalue")
    )
    cleanup(bufnr)
  end)
end

function cases.test_run_advance_moves_and_run_above_excludes_current()
  with_fake_session(function(requests)
    local bufnr, model = make_buffer({
      "# %% [one]",
      "one = 1",
      "# %% [two]",
      "two = 2",
      "# %% [three]",
      "three = 3",
    })
    vim.api.nvim_set_current_buf(bufnr)
    vim.api.nvim_win_set_cursor(0, { 2, 0 })

    assert(execution.run_cell_advance(bufnr, 1, 0))
    assert(vim.api.nvim_win_get_cursor(0)[1] == 4)
    assert(#requests == 1)
    execution.cancel(bufnr)

    assert(execution.run_above(bufnr, model.cells[3].start_row))
    assert(#requests == 2)
    local queue = assert(execution.get(bufnr))
    assert(queue.active.cell_id == model.cells[1].id)
    assert(#queue.jobs == 1)
    assert(queue.jobs[1].cell_id == model.cells[2].id)
    cleanup(bufnr)
  end)
end

function cases.test_buffer_wipe_cancels_active_and_queued_work()
  with_fake_session(function(requests)
    local bufnr = make_buffer({
      "# %%",
      "one = 1",
      "# %%",
      "two = 2",
    })
    nippy.setup({ output = { background = false } })
    assert(execution.run_all(bufnr))
    assert(#requests == 1)

    vim.api.nvim_buf_delete(bufnr, { force = true })
    assert(execution.get(bufnr) == nil)
    event(requests[1], {
      event = "complete",
      execution_count = 1,
      status = "ok",
    })
    assert(#requests == 1)
  end)
end

function cases.test_cancel_ignores_late_events_and_drops_queued_work()
  with_fake_session(function(requests)
    local bufnr, model = make_buffer({
      "# %%",
      "one = 1",
      "# %%",
      "two = 2",
    })
    assert(execution.run_all(bufnr))
    assert(execution.cancel(bufnr))
    assert(execution.get(bufnr) == nil)

    event(requests[1], {
      event = "complete",
      execution_count = 1,
      status = "ok",
    })
    assert(#requests == 1)
    assert(model.states[model.cells[1].id].status == "unrun")
    cleanup(bufnr)
  end)
end

function cases.test_restart_run_all_and_interrupt_use_session_lifecycle()
  with_fake_session(function(requests, controls)
    local bufnr = make_buffer({ "40 + 2" })
    assert(execution.restart_run_all(bufnr))
    assert(#requests == 1)
    assert(execution.interrupt(bufnr))
    assert(controls.interrupts == 0)

    event(requests[1], { event = "started" })
    assert(controls.interrupts == 1)
    cleanup(bufnr)
  end)
end

function cases.test_errors_map_diagnostics_and_reruns_clear_them()
  with_fake_session(function(requests)
    local bufnr, model = make_buffer({ "# %%", "value / 0" })
    local cell = model.cells[1]
    assert(execution.run_cell(bufnr, 1))
    event(requests[1], {
      event = "error",
      exception_type = "ZeroDivisionError",
      frames = {
        {
          cell = true,
          column = 1,
          filename = requests[1].request.filename,
          line = 1,
        },
      },
      message = "division by zero",
      sequence = 1,
      status = "error",
      traceback_text = "ZeroDivisionError: division by zero",
    })
    assert(#vim.diagnostic.get(bufnr, {
      namespace = diagnostics.namespace,
    }) == 1)
    event(requests[1], {
      event = "complete",
      execution_count = 1,
      status = "error",
    })

    local rows = model.rendering[cell.id].rows
    assert(rows[1].text == "Traceback (error)")
    assert(rows[1].kind == "error")

    assert(execution.run_cell(bufnr, 1))
    assert(#vim.diagnostic.get(bufnr, {
      namespace = diagnostics.namespace,
    }) == 0)
    event(requests[2], {
      event = "complete",
      execution_count = 2,
      status = "interrupted",
    })
    rows = model.rendering[cell.id].rows
    assert(rows[1].text == "Execution (interrupted)")
    assert(rows[1].kind == "warn")
    cleanup(bufnr)
  end)
end

function cases.test_real_helper_error_creates_an_offset_diagnostic()
  local bufnr, model = make_buffer({
    "# %%",
    "value = 1",
    "value / 0",
  })
  local python = vim.fn.exepath("python")
  assert(python ~= "")
  local options = assert(config.setup({
    python = python,
    output = { background = false },
  }))
  model.config = options

  local cell_id = model.cells[1].id
  assert(execution.run_cell(bufnr, 1))
  assert(vim.wait(15000, function()
    return model.states[cell_id].status == "error"
  end))

  local values = vim.diagnostic.get(bufnr, {
    namespace = diagnostics.namespace,
  })
  assert(#values == 1)
  assert(values[1].lnum == 2)
  assert(values[1].col == 0)
  assert(values[1].message:find("ZeroDivisionError", 1, true))
  cleanup(bufnr)
end

function cases.test_real_helper_can_be_interrupted_and_reused()
  if vim.fn.has("win32") == 1 then
    return
  end

  local bufnr, model = make_buffer({
    "import time",
    "while True:",
    "    time.sleep(0.05)",
  })
  local python = vim.fn.exepath("python")
  assert(python ~= "")
  local options = assert(config.setup({
    python = python,
    output = { background = false },
  }))
  model.config = options

  local cell_id = model.cells[1].id
  assert(execution.run_cell(bufnr, 0))
  assert(vim.wait(15000, function()
    local active = execution.get(bufnr)
    local running = session.get(bufnr)
    return active
      and active.active
      and active.active.request_id
      and running
      and running.status == "running"
  end))
  assert(execution.interrupt(bufnr))
  assert(vim.wait(15000, function()
    return model.states[cell_id].status == "interrupted"
  end))
  assert(session.get(bufnr) ~= nil)

  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "40 + 2" })
  model = assert(cells.get(bufnr))
  cell_id = model.cells[1].id
  assert(execution.run_cell(bufnr, 0))
  assert(vim.wait(15000, function()
    return model.states[cell_id].status == "fresh"
  end))
  local rows = assert(model.rendering[cell_id].rows)
  assert(rows[#rows].text == "42")
  cleanup(bufnr)
end

return cases

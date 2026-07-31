local fake = require("nippy.backend.fake")
local cells = require("nippy.cells")
local config = require("nippy.config")
local highlights = require("nippy.highlights")
local session = require("nippy.session")

local cases = {}
local uv = vim.uv or vim.loop

local function make_buffer(path)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(bufnr, path)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "21 * 2" })
  return bufnr
end

local function cleanup(bufnr)
  session.stop(bufnr)
  vim.wait(3000, function()
    return session.get(bufnr) == nil
  end)
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end
end

local function write_executable(path, lines)
  vim.fn.writefile(lines, path)
  assert(vim.fn.setfperm(path, "rwx------") == 1)
end

local function temporary_directory()
  local path = vim.fn.tempname()
  assert(vim.fn.mkdir(path, "p") == 1)
  return assert(uv.fs_realpath(path))
end

function cases.test_working_directory_uses_project_then_file_directory()
  local temporary = temporary_directory()
  local project = temporary .. "/project"
  local nested = project .. "/src"
  vim.fn.mkdir(nested, "p")
  vim.fn.writefile({}, project .. "/pyproject.toml")

  local project_buffer = make_buffer(nested .. "/notebook.py")
  assert(session.working_directory(project_buffer) == project)
  cleanup(project_buffer)

  local plain = temporary .. "/plain"
  vim.fn.mkdir(plain, "p")
  local plain_buffer = make_buffer(plain .. "/notebook.py")
  assert(session.working_directory(plain_buffer) == plain)
  cleanup(plain_buffer)
  vim.fn.delete(temporary, "rf")
end

function cases.test_interpreter_resolution_order_and_callback()
  local temporary = temporary_directory()
  local project = temporary .. "/project"
  local virtual = temporary .. "/virtual"
  vim.fn.mkdir(project .. "/.venv/bin", "p")
  vim.fn.mkdir(virtual .. "/bin", "p")
  vim.fn.writefile({}, project .. "/pyproject.toml")
  local project_python = project .. "/.venv/bin/python"
  local virtual_python = virtual .. "/bin/python"
  write_executable(project_python, { "#!/bin/sh", "exit 0" })
  write_executable(virtual_python, { "#!/bin/sh", "exit 0" })

  local bufnr = make_buffer(project .. "/notebook.py")
  local previous = vim.env.VIRTUAL_ENV
  vim.env.VIRTUAL_ENV = virtual
  assert(session.resolve_python(bufnr, { python = nil }) == virtual_python)

  vim.env.VIRTUAL_ENV = nil
  assert(session.resolve_python(bufnr, { python = nil }) == project_python)
  local called_with
  local resolved = session.resolve_python(bufnr, {
    python = function(value)
      called_with = value
      return project_python
    end,
  })
  assert(resolved == project_python)
  assert(called_with == bufnr)

  local env = vim.fn.exepath("env")
  assert(env ~= "")
  local configured = { "env", "NIPPY_TEST_WRAPPER=1", project_python }
  local command = session.resolve_python(bufnr, { python = configured })
  assert(vim.deep_equal(command, {
    env,
    "NIPPY_TEST_WRAPPER=1",
    project_python,
  }))
  assert(configured[1] == "env")

  local callback_command = session.resolve_python(bufnr, {
    python = function()
      return { "env", project_python }
    end,
  })
  assert(vim.deep_equal(callback_command, { env, project_python }))

  vim.env.VIRTUAL_ENV = previous
  cleanup(bufnr)
  vim.fn.delete(temporary, "rf")
end

function cases.test_start_reports_failed_ipython_preflight()
  local temporary = temporary_directory()
  local fake_python = temporary .. "/python"
  write_executable(fake_python, {
    "#!/bin/sh",
    "echo 'IPython import failed' >&2",
    "exit 7",
  })
  local bufnr = make_buffer(temporary .. "/notebook.py")
  config.setup({ python = fake_python })

  local reported
  assert(session.start(bufnr, function(_, err)
    reported = err
  end))
  assert(vim.wait(5000, function()
    return reported ~= nil
  end))
  assert(reported:find("IPython import failed", 1, true))
  assert(session.get(bufnr) == nil)

  cleanup(bufnr)
  vim.fn.delete(temporary, "rf")
end

function cases.test_unknown_request_id_stops_a_malformed_helper()
  local temporary = temporary_directory()
  local fake_python = temporary .. "/python"
  write_executable(fake_python, {
    "#!/bin/sh",
    'if [ "$1" = "-c" ]; then exit 0; fi',
    "printf '%s\\n' '{\"protocol\":1,\"request_id\":999,'"
      .. '\'"event":"complete","status":"ok",\''
      .. "'\"execution_count\":null}' >&3",
    "sleep 2",
  })
  local bufnr = make_buffer(temporary .. "/notebook.py")
  config.setup({ python = fake_python })

  local ready = false
  local notification
  local previous_notify = vim.notify
  vim.notify = function(message)
    notification = message
  end
  assert(session.start(bufnr, function(value, err)
    assert(value, err)
    ready = true
  end))
  assert(vim.wait(5000, function()
    return ready and session.get(bufnr) == nil
  end))
  vim.notify = previous_notify

  assert(notification:find("unknown request_id", 1, true))
  cleanup(bufnr)
  vim.fn.delete(temporary, "rf")
end

function cases.test_real_helper_executes_crashes_and_restarts_cleanly()
  local temporary = temporary_directory()
  local bufnr = make_buffer(temporary .. "/notebook.py")
  local python = vim.fn.exepath("python")
  assert(python ~= "")
  local env = vim.fn.exepath("env")
  assert(env ~= "")
  local options = assert(config.setup({
    python = { env, "NIPPY_TEST_WRAPPER=1", python },
    output = { background = false },
  }))
  highlights.setup(options.output)
  local model = assert(cells.attach(bufnr, options))
  local cell = model.cells[1]
  assert(fake.execute(bufnr, cell, {
    { kind = "info", text = "Out [old]: 1" },
  }, options.output))

  local events = {}
  local callback_error
  local request_id = session.request(bufnr, {
    op = "execute",
    cell_id = cell.id,
    code = "import os\nprint(os.getcwd())\n21 * 2",
    filename = temporary .. "/notebook.py",
    start_line = 1,
    store_history = true,
  }, function(event, err)
    callback_error = err
    if event then
      table.insert(events, event)
    end
  end)
  assert(request_id == 1)
  assert(vim.wait(15000, function()
    return #events > 0 and events[#events].event == "complete"
  end))
  assert(callback_error == nil)
  assert(events[1].event == "started")
  assert(events[2].event == "stream")
  assert(events[2].text == temporary .. "\n")
  assert(events[3].event == "display")
  assert(events[3].data["text/plain"] == "42")
  assert(events[#events].status == "ok")

  local running = assert(session.get(bufnr))
  local first_pid = running.pid
  local crash_notice
  local previous_notify = vim.notify
  vim.notify = function(message)
    crash_notice = message
  end
  running.process:kill("sigkill")
  assert(vim.wait(10000, function()
    return session.get(bufnr) == nil
  end))
  vim.notify = previous_notify
  assert(crash_notice:find("helper exited", 1, true))
  assert(model.states[cell.id].status == "stale-session")
  assert(model.states[cell.id].stale_reason == "previous session")
  assert(model.rendering[cell.id].rows[1].kind == "stale")

  local restarted
  assert(session.start(bufnr, function(value, err)
    assert(value, err)
    restarted = value
  end))
  assert(vim.wait(15000, function()
    return restarted ~= nil
  end))
  assert(restarted.pid ~= first_pid)

  local explicitly_restarted
  assert(session.restart(bufnr, function(value, err)
    assert(value, err)
    explicitly_restarted = value
  end))
  assert(vim.wait(15000, function()
    return explicitly_restarted ~= nil
  end))
  assert(explicitly_restarted.pid ~= restarted.pid)
  assert(session.stop(bufnr))
  assert(vim.wait(10000, function()
    return session.get(bufnr) == nil
  end))

  cleanup(bufnr)
  vim.fn.delete(temporary, "rf")
end

return cases

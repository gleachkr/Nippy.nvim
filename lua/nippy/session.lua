local config = require("nippy.config")
local protocol = require("nippy.protocol")
local cells = require("nippy.cells")
local state = require("nippy.state")

local M = {}

local uv = vim.uv or vim.loop
local sessions = {}
local root_markers = {
  ".git",
  "pyproject.toml",
  "setup.cfg",
  "setup.py",
  "requirements.txt",
}
local capture_limit = 64 * 1024

local source = debug.getinfo(1, "S").source:sub(2)
local plugin_root = vim.fs.normalize(vim.fn.fnamemodify(source, ":p:h:h:h"))
local helper_path = plugin_root .. "/python"

local function close(handle)
  if handle and not handle:is_closing() then
    handle:close()
  end
end

local function append_bounded(current, chunk)
  local combined = current .. (chunk or "")
  if #combined <= capture_limit then
    return combined
  end
  return combined:sub(-capture_limit)
end

local function notify(message, level)
  vim.notify("nippy: " .. message, level or vim.log.levels.ERROR)
end

local function call_callback(callback, ...)
  local called, err = pcall(callback, ...)
  if not called then
    notify("session callback failed: " .. tostring(err))
  end
end

local function mark_stale(bufnr)
  local model = cells.get(bufnr)
  if model then
    state.end_session(model)
  end
end

local function project_root(bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name == "" then
    return vim.fn.getcwd()
  end

  local directory = vim.fs.dirname(vim.fs.normalize(name))
  return vim.fs.root(directory, root_markers) or directory
end

function M.working_directory(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return nil, "invalid buffer"
  end
  return project_root(bufnr)
end

local function valid_command(value)
  if type(value) == "string" then
    return value ~= ""
  end
  if type(value) ~= "table" or not vim.islist(value) or #value == 0 then
    return false
  end
  for _, argument in ipairs(value) do
    if type(argument) ~= "string" or argument == "" then
      return false
    end
  end
  return true
end

local function executable(candidate, cwd)
  if type(candidate) ~= "string" or candidate == "" then
    return nil
  end

  local expanded = vim.fn.expand(candidate)
  if expanded:find("/", 1, true) then
    if not vim.startswith(expanded, "/") then
      expanded = vim.fs.normalize(cwd .. "/" .. expanded)
    end
    if vim.fn.executable(expanded) == 1 then
      return expanded
    end
    return nil
  end

  local path = vim.fn.exepath(expanded)
  return path ~= "" and path or nil
end

function M.resolve_python(bufnr, options)
  options = options or config.get()
  local cwd, cwd_err = M.working_directory(bufnr)
  if not cwd then
    return nil, cwd_err
  end

  local configured = options.python
  if type(configured) == "function" then
    local called, value = pcall(configured, bufnr)
    if not called then
      return nil, "python resolver failed: " .. tostring(value)
    end
    configured = value
    if not valid_command(configured) then
      return nil, "python resolver must return a valid command"
    end
  end

  if configured ~= nil then
    if not valid_command(configured) then
      return nil, "configured Python command is invalid"
    end
    local candidate = configured
    if type(configured) == "table" then
      candidate = configured[1]
    end
    local resolved = executable(candidate, cwd)
    if not resolved then
      return nil, "configured Python command is not executable"
    end
    if type(configured) == "table" then
      local command = vim.deepcopy(configured)
      command[1] = resolved
      return command
    end
    return resolved
  end

  local candidates = {}
  if vim.env.VIRTUAL_ENV and vim.env.VIRTUAL_ENV ~= "" then
    table.insert(candidates, vim.env.VIRTUAL_ENV .. "/bin/python")
  end
  table.insert(candidates, cwd .. "/.venv/bin/python")
  table.insert(candidates, "python3")
  table.insert(candidates, "python")

  for _, candidate in ipairs(candidates) do
    local resolved = executable(candidate, cwd)
    if resolved then
      return resolved
    end
  end
  return nil, "no Python interpreter found"
end

local function python_path()
  local previous = vim.env.PYTHONPATH
  if previous and previous ~= "" then
    return helper_path .. ":" .. previous
  end
  return helper_path
end

local function environment()
  local values = vim.fn.environ()
  values.PYTHONPATH = python_path()
  values.NIPPY_PROTOCOL_FD = "3"

  local result = {}
  for key, value in pairs(values) do
    table.insert(result, key .. "=" .. tostring(value))
  end
  table.sort(result)
  return result
end

local function finish_callbacks(session, err)
  local callbacks = session.start_callbacks
  session.start_callbacks = {}
  for _, callback in ipairs(callbacks) do
    call_callback(callback, err and nil or session, err)
  end
end

local function fail_pending(session, message)
  local pending = session.pending
  session.pending = {}
  for _, request in pairs(pending) do
    call_callback(request.callback, nil, message)
  end
end

local function close_pipes(session)
  for _, name in ipairs({ "stdin", "stdout", "stderr", "protocol_pipe" }) do
    local pipe = session[name]
    if pipe then
      pcall(pipe.read_stop, pipe)
      close(pipe)
      session[name] = nil
    end
  end
end

local function stopped(session, message, unexpected)
  if sessions[session.bufnr] ~= session then
    return
  end

  local restart_callbacks = session.restart_callbacks or {}
  sessions[session.bufnr] = nil
  session.status = "stopped"
  close_pipes(session)
  close(session.process)
  session.process = nil
  fail_pending(session, message or "session stopped")
  finish_callbacks(session, message)
  mark_stale(session.bufnr)

  if unexpected then
    notify(message or "helper stopped unexpectedly")
  end

  for _, callback in ipairs(restart_callbacks) do
    vim.schedule(function()
      local started, start_err = M.start(session.bufnr, callback)
      if not started then
        call_callback(callback, nil, start_err)
      end
    end)
  end
end

local function protocol_failure(session, message)
  if
    session.status == "stopped"
    or session.status == "stopping"
    or session.failure
  then
    return
  end
  session.failure = "protocol error: " .. message
  session.status = "failing"
  if session.process then
    pcall(session.process.kill, session.process, "sigterm")
  else
    stopped(session, session.failure, true)
  end
end

local function dispatch(session, message)
  if message.event == nil then
    return false, "helper sent a request instead of an event"
  end

  local request = session.pending[message.request_id]
  if not request then
    return false, "event has an unknown request_id"
  end

  if message.event ~= "complete" and message.event ~= "started" then
    if message.sequence <= request.sequence then
      return false, "event sequence is not monotonically increasing"
    end
    request.sequence = message.sequence
  end

  call_callback(request.callback, message, nil)
  if message.event == "complete" then
    session.pending[message.request_id] = nil
  end
  return true
end

local function begin_reading(session)
  session.decoder = protocol.new_decoder(function(message)
    return dispatch(session, message)
  end, function(message)
    protocol_failure(session, message)
  end)

  session.protocol_pipe:read_start(function(err, chunk)
    vim.schedule(function()
      if sessions[session.bufnr] ~= session then
        return
      end
      if err then
        protocol_failure(session, "pipe read failed: " .. err)
        return
      end
      session.decoder:feed(chunk)
    end)
  end)

  local function capture(name)
    session[name]:read_start(function(err, chunk)
      vim.schedule(function()
        if sessions[session.bufnr] ~= session then
          return
        end
        if err then
          session[name .. "_text"] =
            append_bounded(session[name .. "_text"], "\n" .. err)
        elseif chunk then
          session[name .. "_text"] =
            append_bounded(session[name .. "_text"], chunk)
        end
      end)
    end)
  end

  capture("stdout")
  capture("stderr")
end

local function exit_message(session, code, signal)
  if session.failure then
    return session.failure
  end
  local detail = session.stderr_text:gsub("%s+$", "")
  local summary =
    string.format("helper exited with code %d (signal %d)", code, signal)
  if detail ~= "" then
    if #detail > 2048 then
      detail = "…" .. detail:sub(-2047)
    end
    return summary .. ": " .. detail
  end
  return summary
end

local function command_with(command, arguments)
  local result
  if type(command) == "table" then
    result = vim.deepcopy(command)
  else
    result = { command }
  end
  vim.list_extend(result, arguments)
  return result
end

local function spawn_helper(session)
  session.stdin = uv.new_pipe(false)
  session.stdout = uv.new_pipe(false)
  session.stderr = uv.new_pipe(false)
  session.protocol_pipe = uv.new_pipe(false)

  local command = command_with(session.python, { "-m", "nippy_helper" })
  local program = table.remove(command, 1)
  local handle, pid
  handle, pid = uv.spawn(program, {
    args = command,
    cwd = session.cwd,
    env = environment(),
    stdio = {
      session.stdin,
      session.stdout,
      session.stderr,
      session.protocol_pipe,
    },
  }, function(code, signal)
    vim.schedule(function()
      local unexpected = session.status ~= "stopping"
      local message = exit_message(session, code, signal)
      stopped(session, message, unexpected)
    end)
  end)

  if not handle then
    close_pipes(session)
    stopped(session, "failed to spawn helper: " .. tostring(pid), false)
    return
  end

  session.process = handle
  session.pid = pid
  session.status = "running"
  local model = cells.get(session.bufnr)
  if model then
    state.begin_session(model)
  end
  begin_reading(session)
  for _, line in ipairs(session.outbound) do
    session.stdin:write(line, function(err)
      if err then
        vim.schedule(function()
          protocol_failure(session, "request write failed: " .. err)
        end)
      end
    end)
  end
  session.outbound = {}
  finish_callbacks(session, nil)
end

local function check_ipython(session)
  local command = command_with(session.python, {
    "-c",
    "import IPython; import nippy_helper",
  })
  session.preflight = vim.system(command, {
    cwd = session.cwd,
    env = {
      PYTHONPATH = python_path(),
    },
    text = true,
  }, function(result)
    vim.schedule(function()
      if sessions[session.bufnr] ~= session then
        return
      end
      session.preflight = nil
      if result.code ~= 0 then
        local detail = (result.stderr or ""):gsub("%s+$", "")
        if detail == "" then
          detail = "IPython is not importable"
        end
        stopped(session, detail, false)
        return
      end
      spawn_helper(session)
    end)
  end)
end

function M.start(bufnr, callback)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  callback = callback or function() end
  local existing = sessions[bufnr]
  if existing then
    if existing.status == "running" then
      call_callback(callback, existing, nil)
    else
      table.insert(existing.start_callbacks, callback)
    end
    return existing
  end

  local cwd, cwd_err = M.working_directory(bufnr)
  if not cwd then
    return nil, cwd_err
  end
  local python, python_err = M.resolve_python(bufnr, config.get())
  if not python then
    return nil, python_err
  end

  local session = {
    bufnr = bufnr,
    cwd = cwd,
    next_request_id = 1,
    outbound = {},
    pending = {},
    python = python,
    start_callbacks = { callback },
    status = "starting",
    stderr_text = "",
    stdout_text = "",
  }
  sessions[bufnr] = session
  check_ipython(session)
  return session
end

local function send(session, request, callback)
  local request_id = session.next_request_id
  if request_id > protocol.MAX_REQUEST_ID then
    return nil, "request ID limit reached; restart the session"
  end
  session.next_request_id = request_id + 1

  local message = vim.deepcopy(request)
  message.protocol = protocol.VERSION
  message.request_id = request_id
  local line, encode_err = protocol.encode_line(message)
  if not line then
    return nil, encode_err
  end

  session.pending[request_id] = {
    callback = callback,
    sequence = 0,
  }
  if session.status == "running" then
    session.stdin:write(line, function(err)
      if not err then
        return
      end
      vim.schedule(function()
        protocol_failure(session, "request write failed: " .. err)
      end)
    end)
  else
    table.insert(session.outbound, line)
  end
  return request_id
end

function M.request(bufnr, request, callback)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  callback = callback or function() end
  if type(request) ~= "table" then
    return nil, "request must be a table"
  end
  if request.protocol ~= nil or request.request_id ~= nil then
    return nil, "session assigns protocol and request_id fields"
  end

  local active = sessions[bufnr]
  if
    active
    and active.status ~= "running"
    and active.status ~= "starting"
  then
    return nil, "session is stopping"
  end
  if not active then
    local start_err
    active, start_err = M.start(bufnr)
    if not active then
      return nil, start_err
    end
  end
  return send(active, request, callback)
end

function M.stop(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local session = sessions[bufnr]
  if not session then
    return false
  end

  session.status = "stopping"
  if session.preflight then
    session.preflight:kill(15)
    session.preflight = nil
    stopped(session, "session stopped", false)
  elseif session.process then
    close(session.stdin)
    session.stdin = nil
    pcall(session.process.kill, session.process, "sigterm")
  else
    stopped(session, "session stopped", false)
  end
  return true
end

function M.restart(bufnr, callback)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  callback = callback or function() end
  local session = sessions[bufnr]
  if not session then
    return M.start(bufnr, callback)
  end

  session.restart_callbacks = session.restart_callbacks or {}
  table.insert(session.restart_callbacks, callback)
  M.stop(bufnr)
  return true
end

function M.interrupt(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local active = sessions[bufnr]
  if not active or active.status ~= "running" or not active.process then
    return nil, "no running session"
  end
  if vim.tbl_isempty(active.pending) then
    return nil, "no request is running"
  end

  local system = uv.os_uname().sysname
  if system:find("Windows", 1, true) then
    return nil, "interrupt is not supported on Windows"
  end

  local called, result, err =
    pcall(active.process.kill, active.process, "sigint")
  if not called then
    return nil, tostring(result)
  end
  if result == nil or result == false then
    return nil, err or "failed to interrupt helper"
  end
  return true
end

function M.stop_all()
  local buffer_numbers = {}
  for bufnr in pairs(sessions) do
    table.insert(buffer_numbers, bufnr)
  end
  for _, bufnr in ipairs(buffer_numbers) do
    M.stop(bufnr)
  end
end

function M.get(bufnr)
  return sessions[bufnr]
end

return M

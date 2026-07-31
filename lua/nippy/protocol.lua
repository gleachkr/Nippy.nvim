local M = {}

M.VERSION = 1
M.MAX_LINE_BYTES = 1024 * 1024
M.MAX_REQUEST_ID = 9007199254740991

local function fail(message)
  return nil, message
end

local function is_integer(value)
  return type(value) == "number" and value == math.floor(value)
end

local function require_type(message, field, expected)
  if type(message[field]) ~= expected then
    return fail(field .. " must be a " .. expected)
  end

  return true
end

local function require_integer(message, field, minimum, maximum)
  local value = message[field]
  if not is_integer(value) then
    return fail(field .. " must be an integer")
  end
  if value < minimum or (maximum and value > maximum) then
    return fail(field .. " is outside the supported range")
  end

  return true
end

local function require_nonempty_string(message, field)
  local valid, err = require_type(message, field, "string")
  if not valid then
    return nil, err
  end
  if message[field] == "" then
    return fail(field .. " must not be empty")
  end

  return true
end

local function validate_rendering_hints(message)
  for _, field in ipairs({ "display_width", "display_height" }) do
    if message[field] ~= nil then
      local valid, err = require_integer(message, field, 1, 10000)
      if not valid then
        return nil, err
      end
    end
  end
  if message.formatters ~= nil and type(message.formatters) ~= "table" then
    return fail("formatters must be an object")
  end
  return true
end

local function validate_execute(message)
  local valid, err = require_nonempty_string(message, "cell_id")
  if not valid then
    return nil, err
  end

  valid, err = require_type(message, "code", "string")
  if not valid then
    return nil, err
  end

  valid, err = require_nonempty_string(message, "filename")
  if not valid then
    return nil, err
  end

  valid, err = require_integer(message, "start_line", 1)
  if not valid then
    return nil, err
  end

  valid, err = require_type(message, "store_history", "boolean")
  if not valid then
    return nil, err
  end
  return validate_rendering_hints(message)
end

local function validate_inspect(message)
  local valid, err = require_nonempty_string(message, "expression")
  if not valid then
    return nil, err
  end
  return validate_rendering_hints(message)
end

local function validate_sequence(message)
  return require_integer(message, "sequence", 1)
end

local function validate_stream(message)
  local valid, err = validate_sequence(message)
  if not valid then
    return nil, err
  end
  if message.name ~= "stdout" and message.name ~= "stderr" then
    return fail("name must be stdout or stderr")
  end

  return require_type(message, "text", "string")
end

local function validate_display(message)
  local valid, err = validate_sequence(message)
  if not valid then
    return nil, err
  end
  if type(message.data) ~= "table" then
    return fail("data must be an object")
  end
  if type(message.metadata) ~= "table" then
    return fail("metadata must be an object")
  end
  if
    message.display_id ~= vim.NIL and type(message.display_id) ~= "string"
  then
    return fail("display_id must be a string or null")
  end

  return true
end

local function validate_frame(frame)
  if type(frame) ~= "table" then
    return fail("each frame must be an object")
  end

  local valid, err = require_nonempty_string(frame, "filename")
  if not valid then
    return nil, err
  end

  valid, err = require_integer(frame, "line", 1)
  if not valid then
    return nil, err
  end

  if frame.column ~= vim.NIL then
    valid, err = require_integer(frame, "column", 1)
    if not valid then
      return nil, err
    end
  end

  if frame.cell ~= nil and type(frame.cell) ~= "boolean" then
    return fail("cell must be a boolean")
  end

  valid, err = require_type(frame, "function", "string")
  if not valid then
    return nil, err
  end

  return require_type(frame, "source", "string")
end

local function validate_error(message)
  local valid, err = validate_sequence(message)
  if not valid then
    return nil, err
  end
  if message.status ~= "error" then
    return fail("error status must be error")
  end

  for _, field in ipairs({
    "exception_type",
    "message",
    "traceback_text",
  }) do
    valid, err = require_type(message, field, "string")
    if not valid then
      return nil, err
    end
  end

  if type(message.frames) ~= "table" or not vim.islist(message.frames) then
    return fail("frames must be an array")
  end
  for _, frame in ipairs(message.frames) do
    valid, err = validate_frame(frame)
    if not valid then
      return nil, err
    end
  end

  return true
end

local function validate_complete(message)
  local statuses = {
    error = true,
    interrupted = true,
    ok = true,
  }
  if not statuses[message.status] then
    return fail("complete status is invalid")
  end

  if message.execution_count ~= vim.NIL then
    return require_integer(message, "execution_count", 0)
  end

  return true
end

local request_validators = {
  execute = validate_execute,
  inspect = validate_inspect,
  summary = validate_inspect,
}

local event_validators = {
  complete = validate_complete,
  display = validate_display,
  error = validate_error,
  started = function()
    return true
  end,
  stream = validate_stream,
}

function M.validate(message)
  if type(message) ~= "table" then
    return fail("message must be an object")
  end
  if message.protocol ~= M.VERSION then
    return fail("unsupported protocol version")
  end

  local valid, err =
    require_integer(message, "request_id", 1, M.MAX_REQUEST_ID)
  if not valid then
    return nil, err
  end

  local has_op = rawget(message, "op") ~= nil
  local has_event = rawget(message, "event") ~= nil
  if has_op == has_event then
    return fail("message must contain exactly one of op or event")
  end

  local validator
  if has_op then
    if type(message.op) ~= "string" then
      return fail("op must be a string")
    end
    validator = request_validators[message.op]
    if not validator then
      return fail("unknown operation")
    end
  else
    if type(message.event) ~= "string" then
      return fail("event must be a string")
    end
    validator = event_validators[message.event]
    if not validator then
      return fail("unknown event")
    end
  end

  return validator(message)
end

function M.decode_line(line)
  if type(line) ~= "string" then
    return fail("protocol line must be a string")
  end
  if line == "" then
    return fail("protocol line must not be empty")
  end
  if #line > M.MAX_LINE_BYTES then
    return fail("protocol line exceeds maximum size")
  end
  if line:find("[\r\n]") then
    return fail("protocol line contains an unescaped newline")
  end

  local decoded, message = pcall(vim.json.decode, line)
  if not decoded then
    return fail("protocol line is not valid JSON: " .. tostring(message))
  end

  local valid, err = M.validate(message)
  if not valid then
    return nil, err
  end

  return message
end

function M.encode_line(message)
  local valid, err = M.validate(message)
  if not valid then
    return nil, err
  end

  local encoded = vim.json.encode(message)
  if #encoded > M.MAX_LINE_BYTES then
    return fail("protocol message exceeds maximum size")
  end

  return encoded .. "\n"
end

function M.new_decoder(on_message, on_error)
  vim.validate({
    on_error = { on_error, "function" },
    on_message = { on_message, "function" },
  })

  local pending = ""
  local failed = false

  local function reject(message)
    if failed then
      return nil, message
    end
    failed = true
    on_error(message)
    return nil, message
  end

  return {
    feed = function(_, chunk)
      if failed then
        return nil, "protocol decoder has failed"
      end
      if chunk == nil then
        if pending ~= "" then
          return reject("protocol stream ended with an incomplete record")
        end
        return true
      end
      if type(chunk) ~= "string" then
        return reject("protocol chunk must be a string")
      end

      pending = pending .. chunk
      while true do
        local newline = pending:find("\n", 1, true)
        if not newline then
          if #pending > M.MAX_LINE_BYTES then
            return reject("protocol line exceeds maximum size")
          end
          return true
        end

        local line = pending:sub(1, newline - 1)
        pending = pending:sub(newline + 1)
        local message, err = M.decode_line(line)
        if not message then
          return reject(err)
        end
        local accepted, message_err = on_message(message)
        if accepted == false then
          return reject(message_err or "protocol message was rejected")
        end
      end
    end,
  }
end

return M

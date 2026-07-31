local cells = require("nippy.cells")
local request = require("nippy.request")
local session = require("nippy.session")
local view = require("nippy.view")

local M = {}

local function notify(message, level)
  vim.notify("nippy: " .. message, level or vim.log.levels.ERROR)
end

function M.expression_at_cursor(winid)
  winid = winid or vim.api.nvim_get_current_win()
  local cursor = vim.api.nvim_win_get_cursor(winid)
  local line = vim.api.nvim_buf_get_lines(
    vim.api.nvim_win_get_buf(winid),
    cursor[1] - 1,
    cursor[1],
    false
  )[1] or ""
  local index = math.min(cursor[2] + 1, #line)
  if index < 1 or not line:sub(index, index):match("[%w_%.]") then
    return nil, "no identifier under cursor"
  end

  local first = index
  while first > 1 and line:sub(first - 1, first - 1):match("[%w_%.]") do
    first = first - 1
  end
  local last = index
  while last < #line and line:sub(last + 1, last + 1):match("[%w_%.]") do
    last = last + 1
  end

  local expression = line:sub(first, last)
  expression = expression:gsub("^%.+", ""):gsub("%.+$", "")
  if expression == "" then
    return nil, "no identifier under cursor"
  end
  return expression
end

local function start(operation, bufnr, expression)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local model = cells.get(bufnr)
  if not model then
    return nil, "buffer is not attached"
  end

  if expression == nil or expression:match("^%s*$") then
    local value, expression_err = M.expression_at_cursor()
    if not value then
      return nil, expression_err
    end
    expression = value
  else
    expression = vim.trim(expression)
  end

  local parts = {}
  local failure
  local protocol_request = request.extend_rendering_hints({
    expression = expression,
    op = operation,
  }, bufnr, model.config)

  local request_id, err = session.request(
    bufnr,
    protocol_request,
    function(event, callback_err)
      if callback_err then
        notify(callback_err)
        return
      end
      if event.event == "stream" then
        table.insert(parts, event.text)
      elseif event.event == "display" then
        local text = event.data["text/plain"]
        if type(text) == "string" then
          table.insert(parts, text)
        end
      elseif event.event == "error" then
        failure = event.exception_type .. ": " .. event.message
      elseif event.event == "complete" then
        if event.status == "interrupted" then
          notify(operation .. " interrupted", vim.log.levels.WARN)
          return
        end
        local text = failure or table.concat(parts, "\n")
        if text == "" then
          text = operation .. " produced no text output"
        end
        view.open(bufnr, operation, text)
      end
    end
  )
  if not request_id then
    return nil, err
  end
  return request_id
end

function M.inspect(bufnr, expression)
  return start("inspect", bufnr, expression)
end

function M.summary(bufnr, expression)
  return start("summary", bufnr, expression)
end

return M

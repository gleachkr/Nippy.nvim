local M = {}

local defaults = {
  python = nil,
  pattern = "*.py",
  session_scope = "buffer",
  cells = {
    marker = "^#%s*%%%%",
  },
  stale = {
    mode = "prefix",
    debounce_ms = 100,
  },
  limits = {
    max_event_bytes = 256 * 1024,
    max_cell_bytes = 1024 * 1024,
    max_traceback_bytes = 256 * 1024,
    max_retained_bytes = 8 * 1024 * 1024,
  },
  formatters = {
    sympy = true,
    pandas = "auto",
    polars = "auto",
    xarray = "auto",
    torch = {
      mode = "auto",
      lovely = "auto",
      statistics = "cpu-small",
      statistics_max_elements = 100000,
      values_max_elements = 32,
    },
    rich = false,
  },
  output = {
    max_inline_lines = 20,
    max_line_width = "window",
    overflow = "truncate",
    leftcol = true,
    left_bar = "▌",
    pad_background = true,
    pad_extra = 1,
    background = "auto",
    highlights = nil,
    stale_marker = "stale",
  },
}

local current = vim.deepcopy(defaults)

local top_level_keys = {
  cells = true,
  formatters = true,
  limits = true,
  output = true,
  pattern = true,
  python = true,
  session_scope = true,
  stale = true,
}

local section_keys = {
  cells = {
    marker = true,
  },
  stale = {
    debounce_ms = true,
    mode = true,
  },
  limits = {
    max_cell_bytes = true,
    max_event_bytes = true,
    max_retained_bytes = true,
    max_traceback_bytes = true,
  },
  formatters = {
    pandas = true,
    polars = true,
    rich = true,
    sympy = true,
    torch = true,
    xarray = true,
  },
  output = {
    background = true,
    highlights = true,
    left_bar = true,
    leftcol = true,
    max_inline_lines = true,
    max_line_width = true,
    overflow = true,
    pad_background = true,
    pad_extra = true,
    stale_marker = true,
  },
}

local torch_formatter_keys = {
  lovely = true,
  mode = true,
  statistics = true,
  statistics_max_elements = true,
  values_max_elements = true,
}

local highlight_keys = {
  all = true,
  error = true,
  hint = true,
  info = true,
  stale = true,
  warn = true,
}

local function fail(message)
  return nil, message
end

local function is_integer(value)
  return type(value) == "number" and value == math.floor(value)
end

local function check_keys(value, allowed, prefix)
  for key in pairs(value) do
    if not allowed[key] then
      return fail("unknown option: " .. prefix .. key)
    end
  end

  return true
end

local function merge_section(result, name, value)
  if type(value) ~= "table" then
    return fail(name .. " must be a table")
  end

  local valid, err = check_keys(value, section_keys[name], name .. ".")
  if not valid then
    return nil, err
  end

  for key, item in pairs(value) do
    if name == "formatters" and key == "torch" then
      if type(item) ~= "table" then
        return fail("formatters.torch must be a table")
      end
      valid, err = check_keys(item, torch_formatter_keys, "formatters.torch.")
      if not valid then
        return nil, err
      end
      for torch_key, torch_value in pairs(item) do
        result.formatters.torch[torch_key] = torch_value
      end
    else
      result[name][key] = item
    end
  end

  return true
end

local function validate_marker(value)
  if type(value) ~= "string" or value == "" then
    return fail("cells.marker must be a non-empty string")
  end

  local valid = pcall(string.find, "", value)
  if not valid then
    return fail("cells.marker must be a valid Lua pattern")
  end

  return true
end

local function validate_highlights(value)
  if value == nil or type(value) == "string" then
    return true
  end
  if type(value) ~= "table" then
    return fail("output.highlights must be a string or table")
  end

  local valid, err = check_keys(value, highlight_keys, "output.highlights.")
  if not valid then
    return nil, err
  end
  for key, group in pairs(value) do
    if type(group) ~= "string" or group == "" then
      return fail("output.highlights." .. key .. " must be a string")
    end
  end

  return true
end

local function validate_limits(limits)
  for _, name in ipairs({
    "max_event_bytes",
    "max_cell_bytes",
    "max_traceback_bytes",
    "max_retained_bytes",
  }) do
    local value = limits[name]
    if not is_integer(value) or value < 64 then
      return fail("limits." .. name .. " must be an integer of at least 64")
    end
  end

  return true
end

local function validate_formatters(formatters)
  for _, name in ipairs({ "pandas", "polars", "sympy", "xarray" }) do
    local value = formatters[name]
    if value ~= true and value ~= false and value ~= "auto" then
      return fail("formatters." .. name .. " must be boolean or auto")
    end
  end
  if type(formatters.rich) ~= "boolean" then
    return fail("formatters.rich must be a boolean")
  end

  local torch = formatters.torch
  if type(torch) ~= "table" then
    return fail("formatters.torch must be a table")
  end
  local modes = { auto = true, cheap = true, lovely = true, native = true }
  if not modes[torch.mode] then
    return fail("formatters.torch.mode is invalid")
  end
  if
    torch.lovely ~= true
    and torch.lovely ~= false
    and torch.lovely ~= "auto"
  then
    return fail("formatters.torch.lovely must be boolean or auto")
  end
  local statistics = {
    always = true,
    ["cpu-small"] = true,
    never = true,
    small = true,
  }
  if not statistics[torch.statistics] then
    return fail("formatters.torch.statistics is invalid")
  end
  for _, name in ipairs({
    "statistics_max_elements",
    "values_max_elements",
  }) do
    if not is_integer(torch[name]) or torch[name] < 0 then
      return fail(
        "formatters.torch." .. name .. " must be a non-negative integer"
      )
    end
  end
  return true
end

local function validate_output(output)
  if
    not is_integer(output.max_inline_lines) or output.max_inline_lines < 1
  then
    return fail("output.max_inline_lines must be a positive integer")
  end

  if
    output.max_line_width ~= "window"
    and (not is_integer(output.max_line_width) or output.max_line_width < 1)
  then
    return fail("output.max_line_width must be window or a positive integer")
  end

  if output.overflow ~= "truncate" and output.overflow ~= "scroll" then
    return fail("output.overflow must be truncate or scroll")
  end
  if type(output.leftcol) ~= "boolean" then
    return fail("output.leftcol must be a boolean")
  end
  if type(output.left_bar) ~= "string" then
    return fail("output.left_bar must be a string")
  end
  if type(output.pad_background) ~= "boolean" then
    return fail("output.pad_background must be a boolean")
  end
  if not is_integer(output.pad_extra) then
    return fail("output.pad_extra must be an integer")
  end
  output.pad_extra = math.max(0, math.min(16, output.pad_extra))

  if output.background ~= nil and output.background ~= "auto" then
    return fail("output.background must be auto or false")
  end

  local valid, err = validate_highlights(output.highlights)
  if not valid then
    return nil, err
  end
  if type(output.stale_marker) ~= "string" then
    return fail("output.stale_marker must be a string")
  end

  return true
end

function M.validate(options)
  if options == nil then
    options = {}
  end
  if type(options) ~= "table" then
    return fail("configuration must be a table")
  end

  local valid, err = check_keys(options, top_level_keys, "")
  if not valid then
    return nil, err
  end

  local result = vim.deepcopy(defaults)
  for key, value in pairs(options) do
    if section_keys[key] then
      valid, err = merge_section(result, key, value)
      if not valid then
        return nil, err
      end
    else
      result[key] = value
    end
  end

  if type(result.python) == "table" then
    if not vim.islist(result.python) or #result.python == 0 then
      return fail("python argument list must be a non-empty list")
    end
    for _, argument in ipairs(result.python) do
      if type(argument) ~= "string" or argument == "" then
        return fail("python arguments must be non-empty strings")
      end
    end
    result.python = vim.deepcopy(result.python)
  elseif
    result.python ~= nil
    and type(result.python) ~= "string"
    and type(result.python) ~= "function"
  then
    return fail("python must be a string, argument list, function, or nil")
  end
  if type(result.pattern) ~= "string" or result.pattern == "" then
    return fail("pattern must be a non-empty string")
  end
  if not pcall(vim.fn.glob2regpat, result.pattern) then
    return fail("pattern must be a valid Neovim glob")
  end
  if result.session_scope ~= "buffer" then
    return fail("session_scope must be buffer")
  end

  valid, err = validate_marker(result.cells.marker)
  if not valid then
    return nil, err
  end
  if result.stale.mode ~= "prefix" then
    return fail("stale.mode must be prefix")
  end
  if
    not is_integer(result.stale.debounce_ms)
    or result.stale.debounce_ms < 0
    or result.stale.debounce_ms > 10000
  then
    return fail("stale.debounce_ms must be between 0 and 10000")
  end

  valid, err = validate_limits(result.limits)
  if not valid then
    return nil, err
  end

  valid, err = validate_formatters(result.formatters)
  if not valid then
    return nil, err
  end

  if result.output.background == false then
    result.output.background = nil
  end

  valid, err = validate_output(result.output)
  if not valid then
    return nil, err
  end

  return result
end

function M.setup(options)
  local validated, err = M.validate(options)
  if not validated then
    return nil, err
  end

  current = validated
  return vim.deepcopy(current)
end

function M.get()
  return vim.deepcopy(current)
end

function M.defaults()
  return vim.deepcopy(defaults)
end

return M

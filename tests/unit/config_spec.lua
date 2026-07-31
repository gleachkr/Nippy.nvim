local config = require("nippy.config")

local cases = {}

local function assert_invalid(options, expected)
  local value, err = config.validate(options)
  assert(value == nil)
  assert(err:find(expected, 1, true), err)
end

function cases.test_defaults_are_complete_and_copied()
  local first = config.defaults()
  local second = config.defaults()

  assert(first.output.max_inline_lines == 20)
  assert(first.output.max_line_width == "window")
  assert(first.output.overflow == "truncate")
  assert(first.output.leftcol == true)
  assert(first.output.left_bar == "▌")
  assert(first.output.pad_background == true)
  assert(first.output.pad_extra == 1)
  assert(first.output.background == "auto")
  assert(first.output.stale_marker == "stale")
  assert(first.limits.max_event_bytes == 256 * 1024)
  assert(first.limits.max_cell_bytes == 1024 * 1024)
  assert(first.limits.max_traceback_bytes == 256 * 1024)
  assert(first.limits.max_retained_bytes == 8 * 1024 * 1024)
  assert(first.formatters.sympy == true)
  assert(first.formatters.pandas == "auto")
  assert(first.formatters.torch.mode == "auto")
  assert(first.formatters.torch.statistics == "cpu-small")
  assert(first.formatters.torch.statistics_max_elements == 100000)
  assert(first.formatters.torch.values_max_elements == 32)
  assert(first.formatters.rich == false)

  first.output.pad_extra = 9
  assert(second.output.pad_extra == 1)
end

function cases.test_nested_options_merge_without_losing_defaults()
  local value = assert(config.validate({
    output = {
      overflow = "scroll",
      pad_extra = 4,
    },
  }))

  assert(value.output.overflow == "scroll")
  assert(value.output.pad_extra == 4)
  assert(value.output.left_bar == "▌")
end

function cases.test_formatter_options_merge_and_validate()
  local value = assert(config.validate({
    formatters = {
      pandas = false,
      torch = {
        mode = "cheap",
        statistics = "never",
      },
    },
  }))

  assert(value.formatters.pandas == false)
  assert(value.formatters.torch.mode == "cheap")
  assert(value.formatters.torch.statistics == "never")
  assert(value.formatters.torch.values_max_elements == 32)
  assert_invalid({ formatters = { pandas = "always" } }, "pandas")
  assert_invalid({ formatters = { torch = { typo = true } } }, "torch.typo")
  assert_invalid({ formatters = { torch = { mode = "unsafe" } } }, "mode")
  assert_invalid({
    formatters = {
      torch = { statistics_max_elements = -1 },
    },
  }, "statistics_max_elements")
end

function cases.test_python_accepts_and_copies_argument_lists()
  local command = { "bwrap", "--ro-bind", "/", "/", "python3" }
  local value = assert(config.validate({ python = command }))

  assert(vim.deep_equal(value.python, command))
  value.python[1] = "changed"
  assert(command[1] == "bwrap")

  assert_invalid({ python = {} }, "non-empty list")
  assert_invalid({ python = { "python", "" } }, "non-empty strings")
  assert_invalid({ python = { "python", 1 } }, "non-empty strings")
  assert_invalid({ python = { executable = "python" } }, "non-empty list")
end

function cases.test_pad_extra_is_clamped()
  local low = assert(config.validate({ output = { pad_extra = -10 } }))
  local high = assert(config.validate({ output = { pad_extra = 100 } }))

  assert(low.output.pad_extra == 0)
  assert(high.output.pad_extra == 16)
end

function cases.test_false_disables_automatic_background()
  local value = assert(config.validate({
    output = {
      background = false,
    },
  }))

  assert(value.output.background == nil)
end

function cases.test_unknown_and_invalid_options_are_rejected()
  assert_invalid({ typo = true }, "unknown option: typo")
  assert_invalid({ output = { typo = true } }, "output.typo")
  assert_invalid({ output = { overflow = "wrap" } }, "overflow")
  assert_invalid({ output = { leftcol = "yes" } }, "leftcol")
  assert_invalid({ output = { pad_extra = 1.5 } }, "pad_extra")
  assert_invalid({ limits = { max_cell_bytes = 63 } }, "max_cell_bytes")
  assert_invalid({ limits = { typo = 100 } }, "limits.typo")
  assert_invalid({ cells = { marker = "[" } }, "valid Lua pattern")
  assert_invalid({ session_scope = "project" }, "session_scope")
end

function cases.test_highlight_overrides_are_validated()
  local string_value = assert(config.validate({
    output = {
      highlights = "Comment",
    },
  }))
  local table_value = assert(config.validate({
    output = {
      highlights = {
        error = "ErrorMsg",
        stale = "Comment",
      },
    },
  }))

  assert(string_value.output.highlights == "Comment")
  assert(table_value.output.highlights.error == "ErrorMsg")
  assert_invalid({
    output = {
      highlights = { unknown = "Comment" },
    },
  }, "output.highlights.unknown")
end

return cases

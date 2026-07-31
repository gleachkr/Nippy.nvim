local config = require("nippy.config")
local highlights = require("nippy.highlights")

local cases = {}

local function set_sources()
  vim.api.nvim_set_hl(0, "DiagnosticVirtualTextError", {
    bold = true,
    fg = 0xff0000,
  })
  vim.api.nvim_set_hl(0, "DiagnosticVirtualTextWarn", { fg = 0xffff00 })
  vim.api.nvim_set_hl(0, "DiagnosticVirtualTextHint", { fg = 0x00ffff })
  vim.api.nvim_set_hl(0, "DiagnosticVirtualTextInfo", { fg = 0x00ff00 })
  vim.api.nvim_set_hl(0, "Comment", { fg = 0x888888, italic = true })
end

function cases.test_dark_and_light_background_blending()
  assert(highlights.blend_background(0x101010) == 0x313131)
  assert(highlights.blend_background(0xf0f0f0) == 0xdddddd)
end

function cases.test_auto_background_preserves_source_attributes()
  set_sources()
  vim.api.nvim_set_hl(0, "Normal", { bg = 0x101010, fg = 0xffffff })
  local output = config.defaults().output
  highlights.setup(output)

  local value = vim.api.nvim_get_hl(0, {
    link = false,
    name = "NippyVirtError",
  })
  assert(value.bg == 0x313131)
  assert(value.fg == 0xff0000)
  assert(value.bold == true)
end

function cases.test_string_and_table_overrides()
  set_sources()
  vim.api.nvim_set_hl(0, "Normal", { bg = 0x101010 })
  vim.api.nvim_set_hl(0, "Special", { fg = 0x123456, underline = true })

  local output = config.defaults().output
  output.highlights = "Special"
  highlights.setup(output)
  local normal = vim.api.nvim_get_hl(0, {
    link = false,
    name = "NippyVirtInfo",
  })
  local stale = vim.api.nvim_get_hl(0, {
    link = false,
    name = "NippyVirtStale",
  })
  assert(normal.fg == 0x123456)
  assert(normal.underline == true)
  assert(stale.fg == 0x888888)

  output.highlights = {
    all = "Special",
    error = "DiagnosticVirtualTextError",
    stale = "Special",
  }
  highlights.setup(output)
  normal = vim.api.nvim_get_hl(0, {
    link = false,
    name = "NippyVirtError",
  })
  stale = vim.api.nvim_get_hl(0, {
    link = false,
    name = "NippyVirtStale",
  })
  assert(normal.fg == 0xff0000)
  assert(stale.fg == 0x123456)
end

function cases.test_color_scheme_event_recomputes_groups()
  set_sources()
  vim.api.nvim_set_hl(0, "Normal", { bg = 0x101010 })
  local output = config.defaults().output
  highlights.setup(output)

  vim.api.nvim_set_hl(0, "Normal", { bg = 0xf0f0f0 })
  vim.api.nvim_exec_autocmds("ColorScheme", {})
  local value = vim.api.nvim_get_hl(0, {
    link = false,
    name = "NippyVirtInfo",
  })
  assert(value.bg == 0xdddddd)
end

function cases.test_missing_background_warns_once_and_keeps_links()
  vim.api.nvim_set_hl(0, "Normal", {})
  vim.api.nvim_set_hl(0, "NormalNC", {})
  vim.api.nvim_set_hl(0, "NormalFloat", {})
  local output = config.defaults().output
  local original_notify = vim.notify
  local notifications = 0
  vim.notify = function()
    notifications = notifications + 1
  end

  local passed, err = pcall(function()
    highlights.setup(output)
    highlights.apply()
    local value = vim.api.nvim_get_hl(0, {
      link = true,
      name = "NippyVirtError",
    })
    assert(value.link == "DiagnosticVirtualTextError")
    assert(notifications == 1)
  end)
  vim.notify = original_notify
  assert(passed, err)
end

function cases.test_disabled_background_keeps_semantic_links()
  local output = config.defaults().output
  output.background = nil
  highlights.setup(output)

  local value = vim.api.nvim_get_hl(0, {
    link = true,
    name = "NippyVirtError",
  })
  assert(value.link == "DiagnosticVirtualTextError")
end

return cases

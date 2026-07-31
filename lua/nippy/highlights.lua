local M = {}

local definitions = {
  error = {
    owned = "NippyVirtError",
    source = "DiagnosticVirtualTextError",
  },
  warn = {
    owned = "NippyVirtWarn",
    source = "DiagnosticVirtualTextWarn",
  },
  hint = {
    owned = "NippyVirtHint",
    source = "DiagnosticVirtualTextHint",
  },
  info = {
    owned = "NippyVirtInfo",
    source = "DiagnosticVirtualTextInfo",
  },
  stale = {
    owned = "NippyVirtStale",
    source = "Comment",
  },
}

local output_config
local warned_missing_background = false
local group

local function source_for(kind)
  local definition = definitions[kind]
  local overrides = output_config.highlights
  if type(overrides) == "string" and kind ~= "stale" then
    return overrides
  end
  if type(overrides) == "table" then
    if overrides[kind] then
      return overrides[kind]
    end
    if kind ~= "stale" and overrides.all then
      return overrides.all
    end
  end

  return definition.source
end

local function normal_background()
  for _, name in ipairs({ "Normal", "NormalNC", "NormalFloat" }) do
    local attributes = vim.api.nvim_get_hl(0, {
      link = false,
      name = name,
    })
    if attributes.bg ~= nil then
      return attributes.bg
    end
  end

  return nil
end

local function blend_channel(channel, amount, target)
  return math.floor(channel + (target - channel) * amount + 0.5)
end

function M.blend_background(color)
  local red = math.floor(color / 0x10000) % 0x100
  local green = math.floor(color / 0x100) % 0x100
  local blue = color % 0x100
  local luminance = (red * 299 + green * 587 + blue * 114) / 1000
  local amount = luminance < 128 and 0.14 or 0.08
  local target = luminance < 128 and 255 or 0

  red = blend_channel(red, amount, target)
  green = blend_channel(green, amount, target)
  blue = blend_channel(blue, amount, target)
  return red * 0x10000 + green * 0x100 + blue
end

local function link_groups()
  for kind, definition in pairs(definitions) do
    vim.api.nvim_set_hl(0, definition.owned, {
      link = source_for(kind),
    })
  end
end

function M.apply()
  if not output_config then
    return
  end
  if output_config.background == nil then
    link_groups()
    return
  end

  local background = normal_background()
  if background == nil then
    link_groups()
    if not warned_missing_background then
      warned_missing_background = true
      vim.notify(
        "nippy: no usable Normal background; using linked highlights",
        vim.log.levels.WARN
      )
    end
    return
  end

  local blended = M.blend_background(background)
  for kind, definition in pairs(definitions) do
    local attributes = vim.api.nvim_get_hl(0, {
      link = false,
      name = source_for(kind),
    })
    attributes.bg = blended
    attributes.link = nil
    vim.api.nvim_set_hl(0, definition.owned, attributes)
  end
end

function M.setup(config)
  output_config = vim.deepcopy(config)
  warned_missing_background = false
  group = vim.api.nvim_create_augroup("NippyHighlights", { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = M.apply,
  })
  M.apply()
end

function M.group(kind)
  local definition = definitions[kind]
  return definition and definition.owned or nil
end

return M

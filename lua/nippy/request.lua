local M = {}

local function window_width(bufnr)
  local windows = vim.fn.win_findbuf(bufnr)
  if #windows > 0 and vim.api.nvim_win_is_valid(windows[1]) then
    return vim.api.nvim_win_get_width(windows[1])
  end
  return vim.o.columns
end

function M.rendering_hints(bufnr, options)
  local output = options.output
  local width = output.max_line_width
  if width == "window" then
    width = window_width(bufnr)
  end

  local prefix = output.left_bar ~= "" and output.left_bar .. " " or ""
  width = math.max(1, width - vim.fn.strdisplaywidth(prefix))
  return {
    display_height = output.max_inline_lines,
    display_width = width,
    formatters = vim.deepcopy(options.formatters),
  }
end

function M.extend_rendering_hints(value, bufnr, options)
  return vim.tbl_extend("force", value, M.rendering_hints(bufnr, options))
end

return M

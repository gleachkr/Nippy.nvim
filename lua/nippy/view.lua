local M = {}

local views = {}

local function set_lines(bufnr, lines)
  vim.bo[bufnr].modifiable = true
  vim.bo[bufnr].readonly = false
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].readonly = true
  vim.bo[bufnr].modified = false
end

local function close_previous(source_bufnr)
  local previous = views[source_bufnr]
  if not previous then
    return
  end
  if previous.cursor_autocmd then
    pcall(vim.api.nvim_del_autocmd, previous.cursor_autocmd)
  end
  if previous.winid and vim.api.nvim_win_is_valid(previous.winid) then
    pcall(vim.api.nvim_win_close, previous.winid, true)
  end
  if previous.bufnr and vim.api.nvim_buf_is_valid(previous.bufnr) then
    pcall(vim.api.nvim_buf_delete, previous.bufnr, { force = true })
  end
  views[source_bufnr] = nil
end

function M.open(source_bufnr, kind, text)
  close_previous(source_bufnr)
  local lines = vim.split(text, "\n", { plain = true })
  if #lines == 0 then
    lines = { "" }
  end

  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(
    bufnr,
    string.format("nippy://%s/%d", kind, source_bufnr)
  )
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].filetype = "nippy-" .. kind
  set_lines(bufnr, lines)

  local width = 1
  for _, line in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line))
  end
  width = math.min(width, math.max(1, vim.o.columns - 4))
  local height = math.min(#lines, math.max(1, vim.o.lines - 4))
  local row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1)
  local column = math.max(0, math.floor((vim.o.columns - width) / 2))
  local winid = vim.api.nvim_open_win(bufnr, false, {
    border = "rounded",
    col = column,
    height = height,
    relative = "editor",
    row = row,
    style = "minimal",
    title = " Nippy " .. kind .. " ",
    title_pos = "center",
    width = width,
  })
  vim.wo[winid].wrap = false
  vim.keymap.set("n", "q", function()
    close_previous(source_bufnr)
  end, {
    buffer = bufnr,
    silent = true,
  })
  local cursor_autocmd = vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = source_bufnr,
    callback = function()
      close_previous(source_bufnr)
    end,
    once = true,
  })
  views[source_bufnr] = {
    bufnr = bufnr,
    cursor_autocmd = cursor_autocmd,
    winid = winid,
  }
  return bufnr, winid
end

function M.get(source_bufnr)
  return views[source_bufnr]
end

function M.close(source_bufnr)
  close_previous(source_bufnr)
end

return M

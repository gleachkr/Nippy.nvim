local cells = require("nippy.cells")
local config = require("nippy.config")
local inspection = require("nippy.inspection")
local session = require("nippy.session")
local view = require("nippy.view")

local cases = {}

local function make_buffer(line)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(bufnr, vim.fn.tempname() .. ".py")
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { line })
  local options = assert(config.validate({
    output = { background = false },
  }))
  assert(cells.attach(bufnr, options))
  return bufnr
end

local function cleanup(bufnr)
  if vim.api.nvim_buf_is_valid(bufnr) then
    cells.detach(bufnr)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end
end

function cases.test_expression_at_cursor_captures_the_dotted_chain()
  local bufnr = make_buffer("root.branch.value + 1")
  vim.api.nvim_set_current_buf(bufnr)
  vim.api.nvim_win_set_cursor(0, { 1, 7 })

  assert(inspection.expression_at_cursor() == "root.branch.value")
  cleanup(bufnr)
end

function cases.test_inspection_sends_hints_and_opens_a_read_only_view()
  local bufnr = make_buffer("root.value")
  local previous_request = session.request
  local previous_open = view.open
  local captured
  local callback
  local opened

  session.request = function(request_bufnr, request, request_callback)
    captured = { bufnr = request_bufnr, request = request }
    callback = request_callback
    return 7
  end
  view.open = function(source_bufnr, kind, text)
    opened = {
      bufnr = source_bufnr,
      kind = kind,
      text = text,
    }
    return 9, 10
  end

  local passed, err = pcall(function()
    assert(inspection.inspect(bufnr, "root.value") == 7)
    assert(captured.bufnr == bufnr)
    assert(captured.request.op == "inspect")
    assert(captured.request.expression == "root.value")
    assert(captured.request.display_height == 20)
    assert(captured.request.display_width > 0)
    assert(captured.request.formatters.torch.mode == "auto")

    callback({ event = "started" }, nil)
    callback({
      data = { ["text/plain"] = "root.value\ntype: int\nvalue: 42" },
      event = "display",
    }, nil)
    callback({ event = "complete", status = "ok" }, nil)

    assert(opened.bufnr == bufnr)
    assert(opened.kind == "inspect")
    assert(opened.text:find("value: 42", 1, true))
  end)

  session.request = previous_request
  view.open = previous_open
  cleanup(bufnr)
  assert(passed, err)
end

function cases.test_view_is_a_read_only_scratch_buffer()
  local bufnr = make_buffer("value")
  vim.api.nvim_set_current_buf(bufnr)
  local source_winid = vim.api.nvim_get_current_win()
  local scratch, winid =
    assert(view.open(bufnr, "inspect", "value\ntype: int"))

  assert(vim.bo[scratch].buftype == "nofile")
  assert(vim.bo[scratch].modifiable == false)
  assert(vim.bo[scratch].readonly == true)
  assert(vim.bo[scratch].filetype == "nippy-inspect")
  assert(
    vim.deep_equal(
      vim.api.nvim_buf_get_lines(scratch, 0, -1, false),
      { "value", "type: int" }
    )
  )

  assert(vim.api.nvim_win_is_valid(winid))
  assert(vim.api.nvim_get_current_win() == source_winid)
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = bufnr })
  assert(view.get(bufnr) == nil)
  assert(not vim.api.nvim_win_is_valid(winid))
  cleanup(bufnr)
end

function cases.test_summary_errors_are_shown_without_stopping_session()
  local bufnr = make_buffer("model")
  local previous_request = session.request
  local previous_open = view.open
  local callback
  local opened

  session.request = function(_, _, request_callback)
    callback = request_callback
    return 8
  end
  view.open = function(_, kind, text)
    opened = { kind = kind, text = text }
    return 9, 10
  end

  local passed, err = pcall(function()
    assert(inspection.summary(bufnr, "model") == 8)
    callback({
      event = "error",
      exception_type = "InspectionError",
      message = "torchinfo summary requires both torch and torchinfo",
    }, nil)
    callback({ event = "complete", status = "error" }, nil)

    assert(opened.kind == "summary")
    assert(opened.text:find("torchinfo", 1, true))
  end)

  session.request = previous_request
  view.open = previous_open
  cleanup(bufnr)
  assert(passed, err)
end

return cases

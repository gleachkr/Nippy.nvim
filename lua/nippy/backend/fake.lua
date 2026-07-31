local cells = require("nippy.cells")
local render = require("nippy.render")
local state = require("nippy.state")

local M = {}

function M.execute(bufnr, cell, rows, output)
  local model = cells.get(bufnr)
  if not model or not model.states[cell.id] then
    return nil, "cell does not belong to the attached buffer"
  end

  state.flush(model)
  if not model.session_active then
    state.begin_session(model)
  end
  local record = model.states[cell.id]
  state.mark_running(model, cell.id)
  local mark, err = render.set(bufnr, cell, rows, output)
  if not mark then
    record.status = "error"
    return nil, err
  end

  state.complete(model, cell.id, {
    prefix_hash = record.current_prefix_hash,
    request_id = nil,
    source_hash = state.hash_source(cells.source(bufnr, cell)),
  }, {
    execution_count = vim.NIL,
    status = "ok",
  })
  return mark
end

return M

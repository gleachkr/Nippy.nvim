local cells = require("nippy.cells")
local diagnostics = require("nippy.diagnostics")
local execution = require("nippy.execution")
local inspection = require("nippy.inspection")
local output = require("nippy.output")
local render = require("nippy.render")
local session = require("nippy.session")

local M = {}

local function current_buffer()
  return vim.api.nvim_get_current_buf()
end

local function report_error(value, err)
  if not value then
    vim.notify("nippy: " .. err, vim.log.levels.ERROR)
  end
end

local function start()
  local started, err = session.start(current_buffer(), report_error)
  if not started then
    report_error(nil, err)
  end
end

local function stop()
  if not execution.stop(current_buffer()) then
    vim.notify("nippy: no session is running", vim.log.levels.INFO)
  end
end

local function restart()
  local started, err = execution.restart(current_buffer(), report_error)
  if not started then
    report_error(nil, err)
  end
end

local function run(action)
  local completed, err = action(current_buffer())
  if not completed then
    report_error(nil, err)
  end
end

local function clear_cell()
  local bufnr = current_buffer()
  local row = vim.api.nvim_win_get_cursor(0)[1] - 1
  local cell = cells.at_row(bufnr, row)
  if not cell then
    report_error(nil, "no attached cell at row")
    return
  end
  local model = cells.get(bufnr)
  render.clear(bufnr, cell)
  output.clear(model, cell.id)
  diagnostics.clear(model, cell.id)
end

local function clear_all()
  local bufnr = current_buffer()
  local model = cells.get(bufnr)
  if not render.clear_all(bufnr) then
    report_error(nil, "buffer is not attached")
    return
  end
  output.clear_all(model)
  diagnostics.clear_all(model)
end

local function inspect(action, arguments)
  local expression = arguments ~= "" and arguments or nil
  local started, err = action(current_buffer(), expression)
  if not started then
    report_error(nil, err)
  end
end

local function open_output()
  local bufnr = current_buffer()
  local row = vim.api.nvim_win_get_cursor(0)[1] - 1
  local cell = cells.at_row(bufnr, row)
  if not cell then
    report_error(nil, "no attached cell at row")
    return
  end
  local opened, err = output.open(bufnr, cell.id)
  if not opened then
    report_error(nil, err)
  end
end

function M.setup()
  vim.api.nvim_create_user_command("NippyStart", start, {
    desc = "Start the Nippy session for this buffer",
    force = true,
  })
  vim.api.nvim_create_user_command("NippyStop", stop, {
    desc = "Stop the Nippy session for this buffer",
    force = true,
  })
  vim.api.nvim_create_user_command("NippyRestart", restart, {
    desc = "Restart the Nippy session for this buffer",
    force = true,
  })
  vim.api.nvim_create_user_command("NippyInterrupt", function()
    run(execution.interrupt)
  end, {
    desc = "Interrupt the running Nippy cell",
    force = true,
  })
  vim.api.nvim_create_user_command("NippyRunCell", function()
    run(execution.run_cell)
  end, {
    desc = "Run the Nippy cell under the cursor",
    force = true,
  })
  vim.api.nvim_create_user_command("NippyRunCellAdvance", function()
    run(execution.run_cell_advance)
  end, {
    desc = "Run the current Nippy cell and move to the next",
    force = true,
  })
  vim.api.nvim_create_user_command("NippyRunAbove", function()
    run(execution.run_above)
  end, {
    desc = "Run Nippy cells above the cursor",
    force = true,
  })
  vim.api.nvim_create_user_command("NippyRunAll", function()
    run(execution.run_all)
  end, {
    desc = "Run all Nippy cells",
    force = true,
  })
  vim.api.nvim_create_user_command("NippyRestartRunAll", function()
    run(execution.restart_run_all)
  end, {
    desc = "Restart Nippy and run all cells",
    force = true,
  })
  vim.api.nvim_create_user_command("NippyInspect", function(arguments)
    inspect(inspection.inspect, arguments.args)
  end, {
    desc = "Inspect a safe identifier in the live Nippy namespace",
    force = true,
    nargs = "?",
  })
  vim.api.nvim_create_user_command("NippySummary", function(arguments)
    inspect(inspection.summary, arguments.args)
  end, {
    desc = "Show an explicit summary for a live Nippy value",
    force = true,
    nargs = "?",
  })
  vim.api.nvim_create_user_command("NippyOpenOutput", open_output, {
    desc = "Open complete retained output for the current Nippy cell",
    force = true,
  })
  vim.api.nvim_create_user_command("NippyClearCell", clear_cell, {
    desc = "Clear output for the Nippy cell under the cursor",
    force = true,
  })
  vim.api.nvim_create_user_command("NippyClearAll", clear_all, {
    desc = "Clear all Nippy output in this buffer",
    force = true,
  })
end

return M

local cells = require("nippy.cells")
local config = require("nippy.config")
local output = require("nippy.output")

local cases = {}

local function with_model(lines, limits, callback)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  local options = assert(config.validate({
    limits = limits,
    output = { background = false },
  }))
  local model = assert(cells.attach(bufnr, options))

  local passed, err = pcall(callback, bufnr, model)
  cells.detach(bufnr)
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end
  assert(passed, err)
end

local function job(model, index)
  return {
    cell_id = model.cells[index or 1].id,
  }
end

local function stream(text, name)
  return {
    event = "stream",
    name = name or "stdout",
    text = text,
  }
end

function cases.test_event_limit_at_below_and_above_boundary()
  local limits = {
    max_cell_bytes = 512,
    max_event_bytes = 64,
    max_retained_bytes = 1024,
    max_traceback_bytes = 256,
  }
  with_model({ "value = 1" }, limits, function(_, model)
    local exact = job(model)
    assert(output.accept(model, exact, stream(string.rep("x", 64))))
    assert(exact.output_record.bytes == 64)
    assert(exact.output_record.truncated == false)

    local above = job(model)
    assert(output.accept(model, above, stream(string.rep("y", 65))))
    assert(above.output_record.bytes <= 64)
    assert(above.output_record.truncated == true)
    assert(above.output_record.items[1].text:find("event truncated", 1, true))
  end)
end

function cases.test_cell_and_traceback_limits_are_applied_on_arrival()
  local limits = {
    max_cell_bytes = 80,
    max_event_bytes = 256,
    max_retained_bytes = 512,
    max_traceback_bytes = 64,
  }
  with_model({ "value = 1" }, limits, function(_, model)
    local current = job(model)
    assert(output.accept(model, current, stream(string.rep("x", 81))))
    local record = current.output_record
    assert(record.bytes <= 80)
    assert(record.truncated == true)
    assert(record.items[1].text:find("output truncated", 1, true))

    current = job(model)
    assert(output.accept(model, current, {
      event = "error",
      exception_type = "ValueError",
      frames = {},
      message = "bad",
      traceback_text = string.rep("t", 65),
    }))
    record = current.output_record
    assert(record.bytes <= 64)
    assert(record.items[1].text:find("traceback truncated", 1, true))
  end)
end

function cases.test_retained_buffer_limit_evicts_oldest_cell_output()
  local limits = {
    max_cell_bytes = 100,
    max_event_bytes = 100,
    max_retained_bytes = 100,
    max_traceback_bytes = 100,
  }
  with_model(
    {
      "# %%",
      "one = 1",
      "# %%",
      "two = 2",
    },
    limits,
    function(_, model)
      local first = job(model, 1)
      local second = job(model, 2)
      assert(output.accept(model, first, stream(string.rep("a", 70))))
      assert(model.outputs[first.cell_id] ~= nil)

      assert(output.accept(model, second, stream(string.rep("b", 70))))
      assert(model.outputs[first.cell_id] == nil)
      assert(model.outputs[second.cell_id] ~= nil)
      assert(model.retained_output_bytes <= 100)
    end
  )
end

function cases.test_scratch_output_preserves_event_section_order()
  local limits = {
    max_cell_bytes = 1024,
    max_event_bytes = 512,
    max_retained_bytes = 2048,
    max_traceback_bytes = 512,
  }
  with_model({ "value = 1" }, limits, function(_, model)
    local current = job(model)
    assert(output.accept(model, current, stream("one\n")))
    assert(output.accept(model, current, stream("warning\n", "stderr")))
    assert(output.accept(model, current, {
      data = { ["text/plain"] = "42" },
      event = "display",
    }))
    assert(output.accept(model, current, {
      event = "error",
      exception_type = "ValueError",
      frames = {},
      message = "bad",
      traceback_text = "trace",
    }))

    assert(vim.deep_equal(output.scratch_lines(current.output_record), {
      "stdout",
      "one",
      "",
      "stderr",
      "warning",
      "",
      "result",
      "42",
      "",
      "traceback",
      "trace",
    }))
  end)
end

function cases.test_open_output_creates_a_read_only_scratch_buffer()
  local limits = {
    max_cell_bytes = 512,
    max_event_bytes = 256,
    max_retained_bytes = 1024,
    max_traceback_bytes = 256,
  }
  with_model({ "value = 1" }, limits, function(bufnr, model)
    local current = job(model)
    assert(output.accept(model, current, stream("complete output\n")))

    local scratch = assert(output.open(bufnr, current.cell_id))
    assert(vim.bo[scratch].buftype == "nofile")
    assert(vim.bo[scratch].modifiable == false)
    assert(vim.bo[scratch].readonly == true)
    assert(vim.bo[scratch].filetype == "nippy-output")
    assert(
      vim.deep_equal(
        vim.api.nvim_buf_get_lines(scratch, 0, -1, false),
        { "stdout", "complete output" }
      )
    )
  end)
end

return cases

local fake = require("nippy.backend.fake")
local cells = require("nippy.cells")
local config = require("nippy.config")
local highlights = require("nippy.highlights")
local state = require("nippy.state")

local cases = {}

local function with_buffer(lines, callback, debounce_ms)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  local options = assert(config.validate({
    output = { background = false },
    stale = { debounce_ms = debounce_ms or 10 },
  }))
  highlights.setup(options.output)
  local model = assert(cells.attach(bufnr, options))

  local passed, err = pcall(callback, bufnr, model, options)
  cells.detach(bufnr)
  vim.api.nvim_buf_delete(bufnr, { force = true })
  assert(passed, err)
end

local function execute(bufnr, model, options, index)
  local cell = model.cells[index]
  return assert(fake.execute(bufnr, cell, {
    { kind = "info", text = "Out [1]:" },
    { kind = "info", text = cell.id },
  }, options.output))
end

function cases.test_source_hash_normalizes_line_endings()
  local expected = state.hash_source("one\ntwo\nthree")

  assert(state.hash_source("one\r\ntwo\rthree") == expected)
  assert(state.normalize_source("a\r\nb\rc") == "a\nb\nc")
end

function cases.test_prefix_hashes_are_incremental()
  with_buffer({
    "# %%",
    "one = 1",
    "# %%",
    "two = 2",
  }, function(_, model)
    local first = model.states[model.cells[1].id]
    local second = model.states[model.cells[2].id]
    local first_hash = state.hash_source("one = 1")
    local second_hash = state.hash_source("two = 2")
    local first_prefix = vim.fn.sha256(first_hash)

    assert(first.current_source_hash == first_hash)
    assert(first.current_prefix_hash == first_prefix)
    assert(second.current_source_hash == second_hash)
    assert(
      second.current_prefix_hash == vim.fn.sha256(first_prefix .. second_hash)
    )
  end)
end

function cases.test_table_driven_state_transitions()
  local hash = state.hash_source("value")
  local prefix = vim.fn.sha256(hash)
  local base_model = {
    session_active = true,
    session_epoch = 2,
  }
  local base_record = {
    current_prefix_hash = prefix,
    current_source_hash = hash,
    outcome = "fresh",
    prefix_hash = prefix,
    session_epoch = 2,
    source_hash = hash,
    status = "fresh",
  }
  local transition_cases = {
    { expected = "fresh" },
    { expected = "unrun", unrun = true },
    { expected = "running", record = { status = "running" } },
    {
      expected = "stale-session",
      model = { session_active = false },
    },
    {
      expected = "stale-session",
      record = { session_epoch = 1 },
    },
    {
      expected = "stale-local",
      record = { current_source_hash = state.hash_source("changed") },
    },
    {
      expected = "stale-upstream",
      record = { current_prefix_hash = state.hash_source("prefix") },
    },
    { expected = "error", record = { outcome = "error" } },
    {
      expected = "interrupted",
      record = { outcome = "interrupted" },
    },
  }

  for _, item in ipairs(transition_cases) do
    local model = vim.tbl_extend("force", base_model, item.model or {})
    local record = vim.tbl_extend("force", base_record, item.record or {})
    if item.unrun then
      record.source_hash = nil
    end
    local actual = state.evaluate(record, model)
    assert(actual == item.expected, actual .. " ~= " .. item.expected)
  end
end

function cases.test_local_edit_and_revert_restore_fresh_output()
  with_buffer({ "# %%", "value = 1" }, function(bufnr, model, options)
    execute(bufnr, model, options, 1)
    local cell = model.cells[1]
    local record = model.states[cell.id]
    local rendering = model.rendering[cell.id]

    vim.api.nvim_buf_set_lines(bufnr, 1, 2, false, { "value = 2" })
    assert(record.status == "fresh")
    assert(vim.wait(1000, function()
      return record.status == "stale-local"
    end))
    assert(record.stale_reason == "edited")
    assert(rendering.rows[1].text:find("(edited)", 1, true))
    assert(rendering.rows[1].kind == "stale")

    vim.api.nvim_buf_set_lines(bufnr, 1, 2, false, { "value = 1" })
    assert(vim.wait(1000, function()
      return record.status == "fresh"
    end))
    assert(rendering.rows[1].text == "Out [1]:")
    assert(rendering.rows[1].kind == "info")
  end)
end

function cases.test_upstream_change_and_selective_rerun()
  with_buffer({
    "# %%",
    "one = 1",
    "# %%",
    "two = one + 1",
  }, function(bufnr, model, options)
    execute(bufnr, model, options, 1)
    execute(bufnr, model, options, 2)
    local first = model.states[model.cells[1].id]
    local second = model.states[model.cells[2].id]

    vim.api.nvim_buf_set_lines(bufnr, 1, 2, false, { "one = 10" })
    assert(vim.wait(1000, function()
      return first.status == "stale-local"
        and second.status == "stale-upstream"
    end))
    assert(second.stale_reason == "upstream changed")
    assert(
      model.rendering[model.cells[2].id].rows[1].text:find(
        "(upstream changed)",
        1,
        true
      )
    )

    execute(bufnr, model, options, 1)
    assert(first.status == "fresh")
    assert(second.status == "stale-upstream")
  end)
end

function cases.test_new_session_marks_previous_output_stale()
  with_buffer({ "value = 1" }, function(bufnr, model, options)
    execute(bufnr, model, options, 1)
    local record = model.states[model.cells[1].id]
    local first_epoch = model.session_epoch

    state.begin_session(model)
    assert(model.session_epoch == first_epoch + 1)
    assert(record.status == "stale-session")
    assert(record.stale_reason == "previous session")
    assert(
      model.rendering[model.cells[1].id].rows[1].text:find(
        "(previous session)",
        1,
        true
      )
    )
  end)
end

return cases

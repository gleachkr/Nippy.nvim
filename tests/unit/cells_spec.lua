local cells = require("nippy.cells")
local config = require("nippy.config")

local cases = {}
local marker = config.defaults().cells.marker

local function with_buffer(lines, callback)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)

  local passed, err = pcall(callback, bufnr)
  cells.detach(bufnr)
  vim.api.nvim_buf_delete(bufnr, { force = true })
  assert(passed, err)
end

function cases.test_empty_input_is_one_implicit_cell()
  local parsed = cells.parse({}, marker)

  assert(#parsed == 1)
  assert(parsed[1].explicit == false)
  assert(parsed[1].start_row == 0)
  assert(parsed[1].source_start_row == 0)
  assert(parsed[1].end_row == 0)
end

function cases.test_explicit_markers_labels_and_whitespace_are_parsed()
  local parsed = cells.parse({
    "before = 1",
    "#%%",
    "one = 1",
    "#  %% [ training ]",
    "two = 2",
    "# %% [markdown]",
  }, marker)

  assert(#parsed == 4)
  assert(parsed[1].explicit == false)
  assert(parsed[1].end_row == 1)
  assert(parsed[2].marker_row == 1)
  assert(parsed[2].source_start_row == 2)
  assert(parsed[2].end_row == 3)
  assert(parsed[3].label == "training")
  assert(parsed[4].label == "markdown")
  assert(parsed[4].end_row == 6)
end

function cases.test_marker_only_cells_and_narrow_syntax()
  local parsed = cells.parse({
    "# %% [first]",
    "# %%",
    "# %% trailing text",
  }, marker)

  assert(#parsed == 2)
  assert(parsed[1].source_start_row == parsed[1].end_row)
  assert(parsed[2].source_start_row == 2)
  assert(parsed[2].end_row == 3)
end

function cases.test_source_excludes_the_marker()
  with_buffer({
    "# %% [cell]",
    "answer = 42",
    "answer",
  }, function(bufnr)
    local model = assert(cells.attach(bufnr, config.defaults()))
    assert(cells.source(bufnr, model.cells[1]) == "answer = 42\nanswer")
  end)
end

function cases.test_attachment_creates_separate_state_and_render_records()
  with_buffer({ "value = 1" }, function(bufnr)
    local model = assert(cells.attach(bufnr, config.defaults()))
    local cell = model.cells[1]

    assert(cell.status == nil)
    assert(cell.output_mark == nil)
    assert(model.states[cell.id].status == "unrun")
    assert(model.rendering[cell.id].output_mark == nil)
    assert(type(cell.start_mark) == "number")
    assert(type(cell.end_mark) == "number")
  end)
end

function cases.test_ids_survive_edits_before_and_inside_cells()
  with_buffer({
    "# %% [one]",
    "one = 1",
    "# %% [two]",
    "two = 2",
  }, function(bufnr)
    local model = assert(cells.attach(bufnr, config.defaults()))
    local first_id = model.cells[1].id
    local second_id = model.cells[2].id

    vim.api.nvim_buf_set_lines(bufnr, 1, 1, false, { "# comment" })
    model = cells.get(bufnr)
    assert(model.cells[1].id == first_id)
    assert(model.cells[2].id == second_id)

    vim.api.nvim_buf_set_lines(bufnr, 4, 5, false, { "two = 3" })
    model = cells.get(bufnr)
    assert(model.cells[1].id == first_id)
    assert(model.cells[2].id == second_id)
  end)
end

function cases.test_inserting_before_cells_preserves_explicit_ids()
  with_buffer({
    "# %% [one]",
    "one = 1",
    "# %% [two]",
    "two = 2",
  }, function(bufnr)
    local model = assert(cells.attach(bufnr, config.defaults()))
    local first_id = model.cells[1].id
    local second_id = model.cells[2].id

    vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "header = 0" })
    model = cells.get(bufnr)

    assert(#model.cells == 3)
    assert(model.cells[1].explicit == false)
    assert(model.cells[2].id == first_id)
    assert(model.cells[3].id == second_id)
  end)
end

function cases.test_new_marker_does_not_renumber_surviving_cells()
  with_buffer({
    "# %% [one]",
    "one = 1",
    "two = 2",
    "# %% [three]",
    "three = 3",
  }, function(bufnr)
    local model = assert(cells.attach(bufnr, config.defaults()))
    local first_id = model.cells[1].id
    local third_id = model.cells[2].id

    vim.api.nvim_buf_set_lines(bufnr, 2, 2, false, { "# %% [two]" })
    model = cells.get(bufnr)

    assert(#model.cells == 3)
    assert(model.cells[1].id == first_id)
    assert(model.cells[3].id == third_id)
    assert(model.cells[2].id ~= first_id)
    assert(model.cells[2].id ~= third_id)
  end)
end

function cases.test_detach_then_reattach_retires_the_old_callback()
  with_buffer({ "value = 1" }, function(bufnr)
    local first = assert(cells.attach(bufnr, config.defaults()))
    assert(cells.detach(bufnr))
    local second = assert(cells.attach(bufnr, config.defaults()))
    assert(first ~= second)

    vim.api.nvim_buf_set_lines(bufnr, 1, 1, false, { "value = 2" })
    assert(cells.get(bufnr) == second)
    assert(#second.cells == 1)
    assert(second.cells[1].end_row == 2)
  end)
end

function cases.test_cell_lookup_uses_visual_ranges()
  with_buffer({
    "before = 1",
    "# %%",
    "after = 2",
  }, function(bufnr)
    local model = assert(cells.attach(bufnr, config.defaults()))

    assert(cells.at_row(bufnr, 0).id == model.cells[1].id)
    assert(cells.at_row(bufnr, 1).id == model.cells[2].id)
    assert(cells.at_row(bufnr, 2).id == model.cells[2].id)
    assert(cells.at_row(bufnr, 3) == nil)
  end)
end

return cases

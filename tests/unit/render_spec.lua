local fake = require("nippy.backend.fake")
local cells = require("nippy.cells")
local config = require("nippy.config")
local highlights = require("nippy.highlights")
local render = require("nippy.render")

local cases = {}

local function with_buffer(lines, callback)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  local options = config.defaults()
  options.output.background = nil
  highlights.setup(options.output)

  local passed, err = pcall(callback, bufnr, options)
  cells.detach(bufnr)
  vim.api.nvim_buf_delete(bufnr, { force = true })
  assert(passed, err)
end

local function details(bufnr, mark)
  return vim.api.nvim_buf_get_extmark_by_id(
    bufnr,
    cells.namespace,
    mark,
    { details = true }
  )
end

function cases.test_block_chunks_pad_ascii_and_unicode_rows()
  local output = config.defaults().output
  output.background = nil
  local lines = render.build({
    { kind = "info", text = "a" },
    { kind = "warn", text = "界" },
  }, output, 80)

  assert(vim.deep_equal(lines, {
    {
      { "▌ ", "NippyVirtInfo" },
      { "a  ", "NippyVirtInfo" },
    },
    {
      { "▌ ", "NippyVirtWarn" },
      { "界 ", "NippyVirtWarn" },
    },
  }))
end

function cases.test_width_limit_is_display_aware()
  local output = config.defaults().output
  output.max_line_width = 6
  local lines = render.build({
    { kind = "info", text = "界界界" },
  }, output, 80)

  assert(lines[1][2][1] == "界… ")
  assert(vim.fn.strdisplaywidth(lines[1][1][1] .. lines[1][2][1]) == 6)
end

function cases.test_inline_limit_is_applied_before_lines_are_built()
  local output = config.defaults().output
  output.max_inline_lines = 2
  local lines = render.build({
    { kind = "info", text = "one" },
    { kind = "info", text = "two" },
    { kind = "info", text = "three" },
  }, output, 80)

  assert(#lines == 2)
  assert(lines[1][2][1]:match("one"))
  assert(lines[2][2][1]:match("output truncated"))
end

function cases.test_non_final_output_anchors_above_following_source()
  with_buffer({
    "before = 1",
    "# %%",
    "after = 2",
  }, function(bufnr, options)
    local model = assert(cells.attach(bufnr, options))
    local mark = assert(fake.execute(bufnr, model.cells[1], {
      { kind = "info", text = "Out [1]: 1" },
    }, options.output))
    local position = details(bufnr, mark)

    assert(position[1] == 1)
    assert(position[2] == 0)
    assert(position[3].virt_lines_above == true)
    assert(position[3].right_gravity == false)
    assert(position[3].virt_lines_leftcol == true)
    assert(position[3].virt_lines_overflow == "trunc")
    assert(model.states[model.cells[1].id].status == "fresh")
  end)
end

function cases.test_final_output_anchors_at_end_of_last_source_line()
  with_buffer({
    "# %%",
    "answer = 42",
  }, function(bufnr, options)
    options.output.overflow = "scroll"
    options.output.leftcol = false
    local model = assert(cells.attach(bufnr, options))
    local mark = assert(fake.execute(bufnr, model.cells[1], {
      { kind = "info", text = "Out [1]: 42" },
    }, options.output))
    local position = details(bufnr, mark)

    assert(position[1] == 1)
    assert(position[2] == #"answer = 42")
    assert(position[3].virt_lines_above == false)
    assert(position[3].right_gravity == true)
    assert(position[3].virt_lines_leftcol == false)
    assert(position[3].virt_lines_overflow == "scroll")
  end)
end

function cases.test_output_reanchors_after_boundary_edits()
  with_buffer({
    "# %%",
    "x = 1",
    "# %%",
    "y = 2",
  }, function(bufnr, options)
    local model = assert(cells.attach(bufnr, options))
    local cell = model.cells[1]
    local mark = assert(fake.execute(bufnr, cell, {
      { kind = "info", text = "output" },
    }, options.output))

    vim.api.nvim_buf_set_lines(bufnr, 2, 2, false, { "more = 2" })
    local position = details(bufnr, mark)
    assert(position[1] == 3)
    assert(position[2] == 0)

    vim.api.nvim_buf_set_lines(bufnr, 2, 3, false, {})
    position = details(bufnr, mark)
    assert(position[1] == 2)
    assert(position[2] == 0)
  end)
end

function cases.test_eof_anchor_follows_line_splits_and_joins()
  with_buffer({
    "# %%",
    "abc",
  }, function(bufnr, options)
    local model = assert(cells.attach(bufnr, options))
    local mark = assert(fake.execute(bufnr, model.cells[1], {
      { kind = "info", text = "output" },
    }, options.output))

    vim.api.nvim_buf_set_text(bufnr, 1, 1, 1, 1, { "", "" })
    local position = details(bufnr, mark)
    assert(position[1] == 2)
    assert(position[2] == 2)

    vim.api.nvim_buf_set_text(bufnr, 1, 1, 2, 0, { "" })
    position = details(bufnr, mark)
    assert(position[1] == 1)
    assert(position[2] == 3)
  end)
end

function cases.test_rerender_reuses_mark_and_clear_preserves_source()
  with_buffer({ "answer = 42" }, function(bufnr, options)
    local model = assert(cells.attach(bufnr, options))
    local cell = model.cells[1]
    local before = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local first = assert(fake.execute(bufnr, cell, {
      { kind = "info", text = "first" },
    }, options.output))
    local second = assert(fake.execute(bufnr, cell, {
      { kind = "info", text = "second" },
    }, options.output))

    assert(first == second)
    assert(render.clear(bufnr, cell))
    assert(model.rendering[cell.id].output_mark == nil)
    assert(model.states[cell.id] ~= nil)
    assert(
      vim.deep_equal(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), before)
    )
  end)
end

function cases.test_clear_all_keeps_cell_records()
  with_buffer({
    "# %%",
    "one = 1",
    "# %%",
    "two = 2",
  }, function(bufnr, options)
    local model = assert(cells.attach(bufnr, options))
    for _, cell in ipairs(model.cells) do
      assert(fake.execute(bufnr, cell, {
        { kind = "info", text = cell.id },
      }, options.output))
    end

    assert(render.clear_all(bufnr))
    assert(#model.cells == 2)
    for _, cell in ipairs(model.cells) do
      assert(model.rendering[cell.id].output_mark == nil)
      assert(model.states[cell.id] ~= nil)
    end
  end)
end

return cases

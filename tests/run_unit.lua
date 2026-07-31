local modules = {
  "tests.unit.bootstrap_spec",
  "tests.unit.cells_spec",
  "tests.unit.config_spec",
  "tests.unit.diagnostics_spec",
  "tests.unit.execution_spec",
  "tests.unit.highlights_spec",
  "tests.unit.init_spec",
  "tests.unit.inspection_spec",
  "tests.unit.output_spec",
  "tests.unit.protocol_spec",
  "tests.unit.render_spec",
  "tests.unit.session_spec",
  "tests.unit.state_spec",
}

local total = 0
local failed = 0

for _, module_name in ipairs(modules) do
  local loaded, cases = pcall(require, module_name)

  if not loaded then
    failed = failed + 1
    io.stderr:write("✗ " .. module_name .. " (load error)\n")
    io.stderr:write(tostring(cases) .. "\n")
  else
    local names = vim.tbl_keys(cases)
    table.sort(names)

    for _, name in ipairs(names) do
      total = total + 1
      local passed, err = pcall(cases[name])

      if passed then
        io.stdout:write("✓ " .. module_name .. " :: " .. name .. "\n")
      else
        failed = failed + 1
        io.stderr:write("✗ " .. module_name .. " :: " .. name .. "\n")
        io.stderr:write(tostring(err) .. "\n")
      end
    end
  end
end

if failed > 0 then
  io.stderr:write(string.format("\n%d of %d tests failed\n", failed, total))
  vim.cmd("cquit 1")
else
  io.stdout:write(string.format("\n%d tests passed\n", total))
  vim.cmd.quitall({ bang = true })
end

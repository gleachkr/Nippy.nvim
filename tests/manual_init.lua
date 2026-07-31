local source = debug.getinfo(1, "S").source:sub(2)
local root = vim.fs.normalize(vim.fn.fnamemodify(source, ":p:h:h"))

vim.g.mapleader = " "
vim.opt.runtimepath:prepend(root)
vim.opt.swapfile = false

require("nippy").setup({
  python = vim.fn.exepath("python"),
})

local nippy = require("nippy")
local map = function(lhs, rhs, description)
  vim.keymap.set("n", lhs, rhs, { desc = "Nippy: " .. description })
end

map("<leader>nr", nippy.run_cell, "run cell")
map("<leader>nn", nippy.run_cell_advance, "run cell and advance")
map("<leader>nb", nippy.run_above, "run above")
map("<leader>nA", nippy.run_all, "run all")
map("<leader>nR", nippy.restart_run_all, "restart and run all")
map("<leader>nx", nippy.interrupt, "interrupt")
map("<leader>ni", function()
  nippy.inspect(0)
end, "inspect")
map("<leader>ns", function()
  nippy.summary(0)
end, "summary")
map("<leader>no", nippy.open_output, "open output")
map("<leader>nc", nippy.clear_cell, "clear cell")

local cases = {}

function cases.test_project_is_on_runtimepath()
  local source = debug.getinfo(1, "S").source:sub(2)
  local root = vim.fs.normalize(vim.fn.fnamemodify(source, ":p:h:h:h"))
  local paths = vim.opt.runtimepath:get()

  assert(vim.list_contains(paths, root), "project root is not on runtimepath")
end

function cases.test_supported_neovim_api_is_available()
  assert(vim.fn.has("nvim-0.11") == 1, "Neovim 0.11 or newer is required")
  assert(type(vim.api.nvim_buf_set_extmark) == "function")
  assert(type(vim.system) == "function")
end

return cases

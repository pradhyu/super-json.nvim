local M = {}

M.defaults = {
  indent = 2,
  sort_keys = false,
  jq_bin = "jq",
  jq_debounce_ms = 120,
  tree = {
    position = "right", -- "left" | "right" | "float"
    width = 44,
    expand_depth = 2,
    show_values = true,
    show_counts = true,
  },
  breadcrumb = {
    enabled = true,
    auto_attach = true,
    prefix = "󰘦 ",
  },
  md_preview = {
    split = "vertical", -- "vertical" | "horizontal" | "float"
    auto_sync = true,
    debounce_ms = 180,
    show_diagnostics = true,
  },
  keymaps = {
    enabled = true,
    prefix = "<leader>j",
  },
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  return M.options
end

return M

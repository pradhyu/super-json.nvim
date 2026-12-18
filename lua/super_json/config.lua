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
  analytics = {
    duckdb_bin = "duckdb",
    flatten_depth = 2,
    max_col_width = 36,
    page_size = 30,
    union_by_name = true,
    include_filename = true,
    hive_partitioning = true,
    show_footer_stats = true,
    zebra_columns = true,
    zebra_rows = true, -- alternating row background shading (toggle live with `gz`)
    rainbow_columns = false, -- distinct rainbow color per column (toggle live with `gr`)
    rainbow_palette = nil, -- optional custom list of hex colors e.g. { "#7aa2f7", "#9ece6a", ... }
    sql_debounce_ms = 180,
  },
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  return M.options
end

return M

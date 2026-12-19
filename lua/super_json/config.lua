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
  editor = {
    rainbow = false, -- rainbow keys/brackets in JSON & rainbow fields in JSONL (toggle with <leader>jr)
    zebra_rows = true, -- alternating row background in JSON edit buffers (toggle with <leader>jz)
    rainbow_palette = nil, -- optional custom hex list (falls back to analytics.rainbow_palette / built-in 8 colors)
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
    zebra_rows = true, -- alternating row background shading (toggle live with `gz` or `<leader>jz`)
    rainbow_columns = false, -- distinct rainbow color per column (toggle live with `gr` or `<leader>jr`)
    rainbow_palette = nil, -- optional custom list of hex colors e.g. { "#7aa2f7", "#9ece6a", ... }
    prefer_datatables = true, -- delegate <leader>jT / <leader>jG to super-datatables.nvim when installed
    sql_debounce_ms = 180,
  },
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  opts = opts or {}
  local merged = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts)

  -- Support convenient top-level shorthands applying to both Table View and JSON Edit View
  if opts.rainbow_columns ~= nil then
    if not (opts.analytics and opts.analytics.rainbow_columns ~= nil) then
      merged.analytics.rainbow_columns = opts.rainbow_columns == true
    end
    if not (opts.editor and opts.editor.rainbow ~= nil) then
      merged.editor.rainbow = opts.rainbow_columns == true
    end
  end
  if opts.zebra_rows ~= nil then
    if not (opts.analytics and opts.analytics.zebra_rows ~= nil) then
      merged.analytics.zebra_rows = opts.zebra_rows == true
    end
    if not (opts.editor and opts.editor.zebra_rows ~= nil) then
      merged.editor.zebra_rows = opts.zebra_rows == true
    end
  end
  if type(opts.rainbow_palette) == "table" and #opts.rainbow_palette > 0 then
    if not (opts.analytics and opts.analytics.rainbow_palette ~= nil) then
      merged.analytics.rainbow_palette = vim.deepcopy(opts.rainbow_palette)
    end
    if not (opts.editor and opts.editor.rainbow_palette ~= nil) then
      merged.editor.rainbow_palette = vim.deepcopy(opts.rainbow_palette)
    end
  end

  M.options = merged
  return M.options
end

return M

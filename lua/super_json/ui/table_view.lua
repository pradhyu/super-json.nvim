-- Pure-Lua CSV-style 2D virtualized tabular viewport backed by DuckDB.
-- Supports single JSON/JSONL files, unsaved buffers, recursive directories/globs,
-- live filtering, sorting, STRUCT dot-flattening, UNNEST drill-down, SUMMARIZE, and SQL.

local config = require("super_json.config")
local engine = require("super_json.core.duckdb.engine")
local sources = require("super_json.core.duckdb.sources")
local views = require("super_json.core.duckdb.views")
local modals = require("super_json.ui.analytics_modals")
local sql_ui = require("super_json.ui.sql_playground")
local help_ui = require("super_json.ui.help")

local M = {}

local NS = vim.api.nvim_create_namespace("super_json_table_view")
local HL_AUG = vim.api.nvim_create_augroup("SuperJsonTableHighlights", { clear = true })
local active_sessions = {} -- view_buf -> table_state

local DEFAULT_RAINBOW_DARK = {
  "#7aa2f7", -- sky blue
  "#9ece6a", -- emerald green
  "#e0af68", -- amber gold
  "#bb9af7", -- lavender purple
  "#2ac3de", -- cyan teal
  "#f7768e", -- coral rose
  "#ff9e64", -- tangerine orange
  "#73daca", -- mint aqua
}

local DEFAULT_RAINBOW_LIGHT = {
  "#1d4ed8", -- royal blue
  "#15803d", -- forest green
  "#b45309", -- warm amber
  "#7e22ce", -- deep violet
  "#0e7490", -- deep cyan
  "#be123c", -- crimson
  "#c2410c", -- burnt orange
  "#0f766e", -- teal
}

function M.get_rainbow_palette()
  local custom = config.options.analytics and config.options.analytics.rainbow_palette
  if type(custom) == "table" and #custom > 0 then
    return custom, true
  end
  if vim.o.background == "light" then
    return DEFAULT_RAINBOW_LIGHT, false
  end
  return DEFAULT_RAINBOW_DARK, false
end

local function setup_highlights()
  local is_light = vim.o.background == "light"
  local hdr_bg = is_light and "#e2e8f0" or "#1f2937"
  vim.api.nvim_set_hl(0, "SuperJsonTblBanner", { bg = is_light and "#cbd5e1" or "#1e293b", fg = is_light and "#0f172a" or "#f8fafc", bold = true, default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTblHeader", { bg = hdr_bg, fg = is_light and "#1d4ed8" or "#7aa2f7", bold = true, default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTblHeaderActive", { bg = "#2563eb", fg = "#ffffff", bold = true, default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTblHeaderFiltered", { bg = "#065f46", fg = "#6ee7b7", bold = true, default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTblColOdd", { bg = is_light and "#f1f5f9" or "#1c2030", default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTblRowAlt", { bg = is_light and "#edf2f7" or "#22283a", default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTblRowAltColOdd", { bg = is_light and "#e2e8f0" or "#262d42", default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTblCursorRow", { bg = is_light and "#dbeafe" or "#283046", default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTblCursorCell", { bg = "#e0af68", fg = "#15161e", bold = true, default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTblNum", { fg = is_light and "#c2410c" or "#ff9e64", default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTblBool", { fg = is_light and "#7e22ce" or "#bb9af7", bold = true, default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTblNull", { fg = is_light and "#64748b" or "#565f89", italic = true, default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTblNested", { fg = is_light and "#0e7490" or "#2ac3de", default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTblFooter", { bg = is_light and "#e2e8f0" or "#16161e", fg = is_light and "#0369a1" or "#7dcfff", bold = true, default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTblBorder", { fg = is_light and "#94a3b8" or "#3b4261", default = true })

  local palette, is_custom = M.get_rainbow_palette()
  for idx, color in ipairs(palette) do
    local fg_spec = { fg = color }
    local hdr_spec = { bg = hdr_bg, fg = color, bold = true }
    if not is_custom then
      fg_spec.default = true
      hdr_spec.default = true
    end
    vim.api.nvim_set_hl(0, "SuperJsonTblRainbow" .. idx, fg_spec)
    vim.api.nvim_set_hl(0, "SuperJsonTblHeaderRainbow" .. idx, hdr_spec)
  end
end

M.setup_highlights = setup_highlights

vim.api.nvim_create_autocmd("ColorScheme", {
  group = HL_AUG,
  callback = setup_highlights,
})

local function format_cell(val, col_meta)
  if val == nil or val == vim.NIL then
    return "NULL", "SuperJsonTblNull"
  end
  if col_meta.is_nested then
    local raw = tostring(val)
    local ok, dec = pcall(vim.json.decode, raw)
    if ok and type(dec) == "table" then
      if col_meta.badge == "LIST" then
        return string.format("[%d items]", #dec), "SuperJsonTblNested"
      else
        local n = 0
        for _ in pairs(dec) do
          n = n + 1
        end
        return string.format("{%d keys}", n), "SuperJsonTblNested"
      end
    end
    return raw:gsub("[\r\n]+", " "), "SuperJsonTblNested"
  end
  if col_meta.badge == "BOOL" then
    return tostring(val), "SuperJsonTblBool"
  end
  if col_meta.is_numeric then
    return tostring(val), "SuperJsonTblNum"
  end
  return tostring(val):gsub("[\r\n]+", " "), nil
end

local function truncate_display(str, max_w)
  if vim.fn.strdisplaywidth(str) <= max_w then
    return str
  end
  if max_w <= 1 then
    return "…"
  end
  local out = ""
  local chars = vim.fn.strcharpart
  local n = vim.fn.strchars(str)
  for i = 0, n - 1 do
    local ch = chars(str, i, 1)
    if vim.fn.strdisplaywidth(out .. ch) > max_w - 1 then
      break
    end
    out = out .. ch
  end
  return out .. "…"
end

local function pad_cell(str, width, align_right)
  local txt = truncate_display(str, width)
  local dw = vim.fn.strdisplaywidth(txt)
  local pad = math.max(0, width - dw)
  if align_right then
    return string.rep(" ", pad) .. txt
  end
  return txt .. string.rep(" ", pad)
end

local function visible_columns(st)
  local pinned = {}
  local scroll = {}
  for idx, c in ipairs(st.columns) do
    if not st.hidden_cols[c.name] then
      if st.pinned_cols[c.name] then
        pinned[#pinned + 1] = idx
      else
        scroll[#scroll + 1] = idx
      end
    end
  end
  local out = {}
  for _, idx in ipairs(pinned) do
    out[#out + 1] = idx
  end
  local win_w = (st.view_win and vim.api.nvim_win_is_valid(st.view_win)) and vim.api.nvim_win_get_width(st.view_win) or 120
  local used = 8 -- row index column
  for _, idx in ipairs(pinned) do
    used = used + (st.col_widths[idx] or 14) + 3
  end
  local left = math.max(1, st.left_col or 1)
  -- Ensure active column is visible
  local cur_scroll_pos = nil
  for pos, idx in ipairs(scroll) do
    if idx == st.cur_col then
      cur_scroll_pos = pos
      break
    end
  end
  if cur_scroll_pos and cur_scroll_pos < left then
    left = cur_scroll_pos
    st.left_col = left
  end

  local picked = {}
  for pos = left, #scroll do
    local idx = scroll[pos]
    local w = (st.col_widths[idx] or 14) + 3
    if #picked > 0 and used + w > win_w - 2 then
      break
    end
    picked[#picked + 1] = idx
    used = used + w
  end
  -- If active column fell off the right edge, shift left_col right
  if cur_scroll_pos and #picked > 0 then
    local last_picked_pos = left + #picked - 1
    if cur_scroll_pos > last_picked_pos then
      st.left_col = cur_scroll_pos
      return visible_columns(st)
    end
  end

  for _, idx in ipairs(picked) do
    out[#out + 1] = idx
  end
  return out
end

local function compute_widths(st)
  local max_w = (config.options.analytics and config.options.analytics.max_col_width) or 36
  st.col_widths = {}
  for idx, c in ipairs(st.columns) do
    local w = vim.fn.strdisplaywidth(c.name) + #c.badge + 4
    for _, row in ipairs(st.page_rows or {}) do
      local txt = format_cell(row[c.name], c)
      local dw = vim.fn.strdisplaywidth(txt)
      if dw > w then
        w = dw
      end
    end
    st.col_widths[idx] = math.max(8, math.min(max_w, w))
  end
end

local function format_footer(st)
  local col = st.columns[st.cur_col]
  if not col then
    return " 󰆼 Ready "
  end
  local cs = st.footer_stats
  if not cs then
    return string.format(" 📊 Col: %s [%s] │ loading stats...", col.name, col.badge)
  end
  local total = tonumber(cs.total) or 0
  local non_null = tonumber(cs.non_null) or 0
  local nulls = math.max(0, total - non_null)
  local distinct = tonumber(cs.distinct_cnt) or 0
  if col.is_numeric and cs.sum_val ~= nil and cs.sum_val ~= vim.NIL then
    return string.format(
      " 📊 %s [%s] │ COUNT: %d │ DISTINCT: %d │ NULL: %d │ SUM: %.2f │ AVG: %.2f │ MED: %.2f │ MIN: %s │ MAX: %s",
      col.name,
      col.badge,
      total,
      distinct,
      nulls,
      tonumber(cs.sum_val) or 0,
      tonumber(cs.avg_val) or 0,
      tonumber(cs.med_val) or 0,
      tostring(cs.min_val),
      tostring(cs.max_val)
    )
  end
  return string.format(
    " 📊 %s [%s] │ COUNT: %d │ NON-NULL: %d │ NULL: %d │ DISTINCT: %d │ <f> filter │ <gv> freq │ <gs> SUMMARIZE │ <gq> SQL",
    col.name,
    col.badge,
    total,
    non_null,
    nulls,
    distinct
  )
end

local function render_grid(st)
  if not st.view_buf or not vim.api.nvim_buf_is_valid(st.view_buf) then
    return
  end
  setup_highlights()
  compute_widths(st)

  local vis = visible_columns(st)
  st.vis_cols = vis

  local filter_cnt = 0
  for _ in pairs(st.filters) do
    filter_cnt = filter_cnt + 1
  end

  local root_badge = st.root_array and ("$." .. st.root_array) or "$"
  if #st.view_stack > 0 then
    root_badge = root_badge .. " › " .. st.view_stack[#st.view_stack].label
  end

  local rainbow_cols = st.rainbow_columns
  if rainbow_cols == nil then
    rainbow_cols = (config.options.analytics and config.options.analytics.rainbow_columns == true) or false
  end
  local zebra_rows = st.zebra_rows
  if zebra_rows == nil then
    zebra_rows = not (config.options.analytics and config.options.analytics.zebra_rows == false)
  end
  local zebra_cols = st.zebra_columns
  if zebra_cols == nil then
    zebra_cols = not (config.options.analytics and config.options.analytics.zebra_columns == false)
  end
  local palette = M.get_rainbow_palette()
  local palette_len = math.max(1, #palette)

  local banner = string.format(
    " 󰆼 DuckDB │ %s (%s) │ Rows: %d / %d │ Cols: %d │ depth=%d%s%s%s │ %.1fms ",
    st.label,
    root_badge,
    st.filtered_rows or 0,
    st.total_rows or 0,
    #st.columns,
    st.flatten_depth,
    filter_cnt > 0 and string.format(" │ 󰈲 %d Filter%s", filter_cnt, filter_cnt == 1 and "" or "s") or "",
    (st.grep and st.grep ~= "") and (' │  "' .. st.grep .. '"') or "",
    rainbow_cols and " │ 🌈" or "",
    st.last_ms or 0
  )

  local row_w = 5
  local top_seg = { string.rep("─", row_w + 2) }
  local mid_seg = { string.rep("─", row_w + 2) }
  local bot_seg = { string.rep("─", row_w + 2) }
  local hdr_cells = { " " .. pad_cell("#", row_w, true) .. " " }
  local hdr_spans = {}

  for pos, cidx in ipairs(vis) do
    local c = st.columns[cidx]
    local w = st.col_widths[cidx]
    top_seg[#top_seg + 1] = string.rep("─", w + 2)
    mid_seg[#mid_seg + 1] = string.rep("─", w + 2)
    bot_seg[#bot_seg + 1] = string.rep("─", w + 2)

    local tags = {}
    if st.pinned_cols[c.name] then
      tags[#tags + 1] = "🔒"
    end
    if st.filters[c.name] then
      tags[#tags + 1] = "󰈲"
    end
    if st.sort_col == c.name then
      tags[#tags + 1] = (st.sort_dir == "DESC") and "▼" or "▲"
    end
    local suffix = #tags > 0 and (" " .. table.concat(tags, "")) or (" [" .. c.badge .. "]")
    local label = c.name .. suffix
    local cell_txt = " " .. pad_cell(label, w, false) .. " "
    hdr_cells[#hdr_cells + 1] = cell_txt
    hdr_spans[#hdr_spans + 1] = { pos = pos, cidx = cidx, col = c }
  end

  local lines = {
    banner,
    "┌" .. table.concat(top_seg, "┬") .. "┐",
    "│" .. table.concat(hdr_cells, "│") .. "│",
    "├" .. table.concat(mid_seg, "┼") .. "┤",
  }

  local hls = {
    { 0, 0, #lines[1], "SuperJsonTblBanner", 20 },
    { 1, 0, #lines[2], "SuperJsonTblBorder", 20 },
    { 2, 0, #lines[3], "SuperJsonTblHeader", 20 },
    { 3, 0, #lines[4], "SuperJsonTblBorder", 20 },
  }

  -- Highlight header cells (rainbow / active / filtered) and record exact 1-indexed display column click spans
  st.col_click_spans = {}
  do
    local byte_pos = #"│" + #hdr_cells[1] + #"│"
    local disp_col = 1 + vim.fn.strdisplaywidth("│" .. hdr_cells[1] .. "│")
    for i, hs in ipairs(hdr_spans) do
      local cell_str = hdr_cells[i + 1]
      local len = #cell_str
      local disp_w = vim.fn.strdisplaywidth(cell_str)
      st.col_click_spans[#st.col_click_spans + 1] = {
        cidx = hs.cidx,
        col = hs.col,
        start_col = disp_col,
        end_col = disp_col + disp_w - 1,
      }
      if hs.cidx == st.cur_col then
        hls[#hls + 1] = { 2, byte_pos, byte_pos + len, "SuperJsonTblHeaderActive", 70 }
      elseif st.filters[hs.col.name] then
        hls[#hls + 1] = { 2, byte_pos, byte_pos + len, "SuperJsonTblHeaderFiltered", 60 }
      elseif rainbow_cols then
        local r_idx_hl = ((hs.cidx - 1) % palette_len) + 1
        hls[#hls + 1] = { 2, byte_pos, byte_pos + len, "SuperJsonTblHeaderRainbow" .. r_idx_hl, 40 }
      end
      byte_pos = byte_pos + len + #"│"
      disp_col = disp_col + disp_w + 1
    end
  end

  local rows = st.page_rows or {}
  if #rows == 0 then
    lines[#lines + 1] = "│  (No matching rows — press F or <C-f> to clear filters)"
  else
    for r_idx, row in ipairs(rows) do
      local abs_row = (st.top_row - 1) + r_idx
      local is_cur_row = (abs_row == st.cur_row)
      local is_alt_row = zebra_rows and (abs_row % 2 == 0)
      local row_cells = { " " .. pad_cell(tostring(abs_row), row_w, true) .. " " }
      local cell_meta = {}
      for pos, cidx in ipairs(vis) do
        local c = st.columns[cidx]
        local w = st.col_widths[cidx]
        local txt, type_hl = format_cell(row[c.name], c)
        local padded = " " .. pad_cell(txt, w, c.is_numeric) .. " "
        row_cells[#row_cells + 1] = padded
        cell_meta[pos] = { cidx = cidx, len = #padded, type_hl = type_hl }
      end

      local line_idx = #lines -- 0-indexed
      local line_str = "│" .. table.concat(row_cells, "│") .. "│"
      lines[#lines + 1] = line_str

      if is_cur_row then
        hls[#hls + 1] = { line_idx, 0, #line_str, "SuperJsonTblCursorRow", 50 }
      elseif is_alt_row then
        hls[#hls + 1] = { line_idx, 0, #line_str, "SuperJsonTblRowAlt", 30 }
      end

      local bpos = #"│" + #row_cells[1] + #"│"
      for pos, cm in ipairs(cell_meta) do
        if is_cur_row and cm.cidx == st.cur_col then
          hls[#hls + 1] = { line_idx, bpos, bpos + cm.len, "SuperJsonTblCursorCell", 100 }
        else
          if zebra_cols and (pos % 2 == 1) and not is_cur_row then
            local col_bg_hl = is_alt_row and "SuperJsonTblRowAltColOdd" or "SuperJsonTblColOdd"
            hls[#hls + 1] = { line_idx, bpos, bpos + cm.len, col_bg_hl, 40 }
          end
          if rainbow_cols then
            if cm.type_hl == "SuperJsonTblNull" then
              hls[#hls + 1] = { line_idx, bpos, bpos + cm.len, "SuperJsonTblNull", 80 }
            else
              local r_idx_hl = ((cm.cidx - 1) % palette_len) + 1
              hls[#hls + 1] = { line_idx, bpos, bpos + cm.len, "SuperJsonTblRainbow" .. r_idx_hl, 80 }
            end
          elseif cm.type_hl then
            hls[#hls + 1] = { line_idx, bpos, bpos + cm.len, cm.type_hl, 80 }
          end
        end
        bpos = bpos + cm.len + #"│"
      end
    end
  end

  lines[#lines + 1] = "└" .. table.concat(bot_seg, "┴") .. "┘"
  hls[#hls + 1] = { #lines - 1, 0, #lines[#lines], "SuperJsonTblBorder", 20 }

  if not (config.options.analytics and config.options.analytics.show_footer_stats == false) then
    lines[#lines + 1] = format_footer(st)
    hls[#hls + 1] = { #lines - 1, 0, #lines[#lines], "SuperJsonTblFooter", 20 }
  end

  lines[#lines + 1] = " Keys: hjkl nav │ f filter │ fv/fx ==/!= │ / grep │ s/S sort │ u UNNEST │ gr rainbow │ gz rows │ gv freq │ gs SUMMARIZE │ gq SQL │ X export │ ? help │ q quit"

  vim.bo[st.view_buf].modifiable = true
  vim.api.nvim_buf_set_lines(st.view_buf, 0, -1, false, lines)
  vim.bo[st.view_buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(st.view_buf, NS, 0, -1)
  for _, h in ipairs(hls) do
    pcall(vim.api.nvim_buf_set_extmark, st.view_buf, NS, h[1], h[2], {
      end_col = h[3],
      hl_group = h[4],
      priority = h[5] or 50,
    })
  end
end

local function refresh_footer(st)
  local col = st.columns[st.cur_col]
  if not col or not st.session then
    return
  end
  views.column_stats(st.session, col, st, function(stats)
    if st.columns[st.cur_col] and st.columns[st.cur_col].name == col.name then
      st.footer_stats = stats
      render_grid(st)
    end
  end)
end

local function sync_sql_bar(st)
  if not st.sql_buf or not vim.api.nvim_buf_is_valid(st.sql_buf) then
    return
  end
  if st.sql_win and vim.api.nvim_win_is_valid(st.sql_win) and vim.api.nvim_get_current_win() == st.sql_win then
    return
  end
  local sql_text = st.active_inline_sql or views.current_query_sql(st)
  vim.api.nvim_buf_set_lines(st.sql_buf, 0, -1, false, vim.split(sql_text, "\n", { plain = true }))
end

local function close_sql_bar(st)
  if st.sql_win and vim.api.nvim_win_is_valid(st.sql_win) then
    pcall(vim.api.nvim_win_close, st.sql_win, true)
  end
  st.sql_win = nil
  st.sql_buf = nil
end

local function fetch_page(st, also_footer)
  if not st.session then
    return
  end
  if st.view_win and vim.api.nvim_win_is_valid(st.view_win) then
    local h = vim.api.nvim_win_get_height(st.view_win)
    st.page_size = math.max(8, h - 8)
  end
  views.query_page(st.session, st, function(res, err)
    if err then
      vim.notify("super-json: DuckDB query error: " .. err, vim.log.levels.ERROR)
      return
    end
    st.page_rows = res.rows
    st.filtered_rows = res.filtered_rows
    st.last_ms = res.elapsed_ms
    if st.cur_row > math.max(1, st.filtered_rows) then
      st.cur_row = math.max(1, st.filtered_rows)
    end
    if st.top_row > math.max(1, st.filtered_rows) then
      st.top_row = 1
    end
    render_grid(st)
    sync_sql_bar(st)
    if also_footer then
      refresh_footer(st)
    end
  end)
end

local function rebuild_and_fetch(st, view_opts)
  views.build_active_views(st.session, view_opts, function(vinfo, err)
    if err then
      vim.notify("super-json: " .. err, vim.log.levels.ERROR)
      return
    end
    st.columns = vinfo.columns
    st.source_columns = vim.deepcopy(vinfo.columns)
    st.active_inline_sql = nil
    st.total_rows = vinfo.total_rows
    st.filtered_rows = vinfo.total_rows
    st.flatten_depth = vinfo.flatten_depth
    st.cur_col = math.min(st.cur_col or 1, math.max(1, #st.columns))
    st.cur_row = 1
    st.top_row = 1
    st.left_col = 1
    st.footer_stats = nil
    fetch_page(st, true)
  end)
end

local function open_sql_bar(st)
  if st.sql_win and vim.api.nvim_win_is_valid(st.sql_win) then
    vim.api.nvim_set_current_win(st.sql_win)
    return
  end
  if not st.view_win or not vim.api.nvim_win_is_valid(st.view_win) then
    return
  end

  vim.api.nvim_set_current_win(st.view_win)
  vim.cmd("leftabove 4split")
  local sql_win = vim.api.nvim_get_current_win()
  local sql_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[sql_buf].buftype = "nofile"
  vim.bo[sql_buf].bufhidden = "wipe"
  vim.bo[sql_buf].swapfile = false
  vim.bo[sql_buf].filetype = "sql"
  pcall(vim.api.nvim_buf_set_name, sql_buf, "super-json://sql-bar/" .. st.label)
  vim.api.nvim_win_set_buf(sql_win, sql_buf)
  vim.wo[sql_win].winfixheight = true
  vim.wo[sql_win].number = false
  vim.wo[sql_win].relativenumber = false
  vim.wo[sql_win].signcolumn = "no"
  vim.wo[sql_win].wrap = true
  vim.wo[sql_win].winbar = " 󰆼 DuckDB SQL (edits table below!) │ <CR>/<C-s> run │ <C-r> reset │ <Tab> table │ ? help │ q hide "

  st.sql_win = sql_win
  st.sql_buf = sql_buf

  local initial = st.active_inline_sql or views.current_query_sql(st)
  vim.api.nvim_buf_set_lines(sql_buf, 0, -1, false, vim.split(initial, "\n", { plain = true }))

  local function run_bar_sql()
    if not st.sql_buf or not vim.api.nvim_buf_is_valid(st.sql_buf) then
      return
    end
    local raw = vim.trim(table.concat(vim.api.nvim_buf_get_lines(st.sql_buf, 0, -1, false), "\n"))
    if raw == "" then
      raw = "SELECT * FROM flat_data"
    end
    views.apply_inline_sql(st.session, raw, st.source_columns or st.columns, function(res, err)
      if err then
        vim.notify("super-json SQL error: " .. err, vim.log.levels.ERROR)
        return
      end
      st.active_inline_sql = raw
      st.columns = res.columns
      st.total_rows = res.total_rows
      st.filtered_rows = res.total_rows
      st.filters = {}
      st.grep = nil
      st.sort_col = nil
      st.cur_row = 1
      st.top_row = 1
      st.cur_col = math.min(st.cur_col or 1, math.max(1, #st.columns))
      st.footer_stats = nil
      fetch_page(st, true)
    end)
  end

  local function reset_bar_sql()
    st.active_inline_sql = nil
    st.filters = {}
    st.grep = nil
    st.sort_col = nil
    rebuild_and_fetch(st, {
      root_array = st.root_array,
      has_filename = st.has_filename,
      flatten_depth = st.flatten_depth,
      custom_sql = st.custom_sql,
    })
    if st.sql_buf and vim.api.nvim_buf_is_valid(st.sql_buf) then
      vim.api.nvim_buf_set_lines(st.sql_buf, 0, -1, false, { "SELECT * FROM flat_data" })
    end
  end

  vim.keymap.set("n", "<CR>", run_bar_sql, { buffer = sql_buf, silent = true, desc = "Run SQL and update table" })
  vim.keymap.set({ "n", "i" }, "<C-s>", function()
    vim.cmd("stopinsert")
    run_bar_sql()
  end, { buffer = sql_buf, silent = true, desc = "Run SQL and update table" })
  vim.keymap.set({ "n", "i" }, "<C-CR>", function()
    vim.cmd("stopinsert")
    run_bar_sql()
  end, { buffer = sql_buf, silent = true, desc = "Run SQL and update table" })
  vim.keymap.set({ "n", "i" }, "<C-r>", function()
    vim.cmd("stopinsert")
    reset_bar_sql()
  end, { buffer = sql_buf, silent = true, desc = "Reset SQL filter" })
  vim.keymap.set("n", "<Tab>", function()
    if st.view_win and vim.api.nvim_win_is_valid(st.view_win) then
      vim.api.nvim_set_current_win(st.view_win)
    end
  end, { buffer = sql_buf, silent = true, desc = "Focus table view" })
  vim.keymap.set("n", "?", function()
    help_ui.open("sql")
  end, { buffer = sql_buf, silent = true, desc = "SQL Help & Examples" })
  vim.keymap.set("i", "<F1>", function()
    help_ui.open("sql")
  end, { buffer = sql_buf, silent = true, desc = "SQL Help & Examples" })
  vim.keymap.set("n", "q", function()
    close_sql_bar(st)
    if st.view_win and vim.api.nvim_win_is_valid(st.view_win) then
      vim.api.nvim_set_current_win(st.view_win)
    end
  end, { buffer = sql_buf, silent = true, desc = "Hide SQL bar" })
  vim.keymap.set("n", "gq", function()
    close_sql_bar(st)
    if st.view_win and vim.api.nvim_win_is_valid(st.view_win) then
      vim.api.nvim_set_current_win(st.view_win)
    end
  end, { buffer = sql_buf, silent = true, desc = "Hide SQL bar" })
end

local function toggle_sql_bar(st)
  if st.sql_win and vim.api.nvim_win_is_valid(st.sql_win) then
    close_sql_bar(st)
  else
    open_sql_bar(st)
  end
end

local function current_row_obj(st)
  local rel = st.cur_row - st.top_row + 1
  return st.page_rows and st.page_rows[rel] or nil
end

local function attach_keymaps(st)
  local buf = st.view_buf
  local map = function(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, silent = true, nowait = true, desc = "SuperJson Table: " .. desc })
  end

  local function move_col(delta)
    local target = st.cur_col + delta
    while target >= 1 and target <= #st.columns and st.hidden_cols[st.columns[target].name] do
      target = target + (delta > 0 and 1 or -1)
    end
    if target >= 1 and target <= #st.columns then
      st.cur_col = target
      st.footer_stats = nil
      render_grid(st)
      refresh_footer(st)
    end
  end

  local function move_row(delta)
    local max_r = math.max(1, st.filtered_rows or 1)
    local next_r = math.max(1, math.min(max_r, st.cur_row + delta))
    st.cur_row = next_r
    local page_end = st.top_row + st.page_size - 1
    if next_r < st.top_row then
      st.top_row = next_r
      fetch_page(st, false)
    elseif next_r > page_end then
      st.top_row = math.max(1, next_r - st.page_size + 1)
      fetch_page(st, false)
    else
      render_grid(st)
    end
  end

  -- Navigation
  map("l", function() move_col(1) end, "Next column")
  map("<Right>", function() move_col(1) end, "Next column")
  map("<Tab>", function() move_col(1) end, "Next column")
  map("h", function() move_col(-1) end, "Prev column")
  map("<Left>", function() move_col(-1) end, "Prev column")
  map("<S-Tab>", function() move_col(-1) end, "Prev column")
  map("0", function() st.cur_col = 1; st.left_col = 1; render_grid(st); refresh_footer(st) end, "First column")
  map("$", function() st.cur_col = #st.columns; render_grid(st); refresh_footer(st) end, "Last column")
  map("j", function() move_row(vim.v.count1) end, "Next row")
  map("<Down>", function() move_row(vim.v.count1) end, "Next row")
  map("k", function() move_row(-vim.v.count1) end, "Prev row")
  map("<Up>", function() move_row(-vim.v.count1) end, "Prev row")
  map("<C-d>", function() move_row(math.max(5, math.floor(st.page_size / 2))) end, "Half page down")
  map("<C-u>", function() move_row(-math.max(5, math.floor(st.page_size / 2))) end, "Half page up")
  map("gg", function() st.cur_row = 1; st.top_row = 1; fetch_page(st, false) end, "First row")
  map("G", function()
    local max_r = math.max(1, st.filtered_rows or 1)
    st.cur_row = max_r
    st.top_row = math.max(1, max_r - st.page_size + 1)
    fetch_page(st, false)
  end, "Last row")

  -- Filtering
  map("f", function()
    local col = st.columns[st.cur_col]
    if not col then
      return
    end
    modals.open_autofilter(st.session, col, st, function(flt)
      st.filters[col.name] = flt
      st.cur_row = 1
      st.top_row = 1
      fetch_page(st, true)
    end)
  end, "AutoFilter column")

  map("fv", function()
    local col = st.columns[st.cur_col]
    local row = current_row_obj(st)
    if col and row then
      local v = row[col.name]
      if v == nil or v == vim.NIL then
        st.filters[col.name] = { op = "is_null" }
      else
        st.filters[col.name] = { op = "=", value = tostring(v) }
      end
      st.cur_row = 1
      st.top_row = 1
      fetch_page(st, true)
    end
  end, "Filter == active cell")

  map("fx", function()
    local col = st.columns[st.cur_col]
    local row = current_row_obj(st)
    if col and row then
      local v = row[col.name]
      if v == nil or v == vim.NIL then
        st.filters[col.name] = { op = "not_null" }
      else
        st.filters[col.name] = { op = "!=", value = tostring(v) }
      end
      st.cur_row = 1
      st.top_row = 1
      fetch_page(st, true)
    end
  end, "Filter != active cell")

  map("F", function()
    local col = st.columns[st.cur_col]
    if col and st.filters[col.name] then
      st.filters[col.name] = nil
      st.cur_row = 1
      st.top_row = 1
      fetch_page(st, true)
    end
  end, "Clear active column filter")

  map("<C-f>", function()
    st.filters = {}
    st.grep = nil
    st.cur_row = 1
    st.top_row = 1
    fetch_page(st, true)
  end, "Clear all filters")

  map("/", function()
    vim.ui.input({ prompt = "Global Search across all columns (empty to clear): ", default = st.grep or "" }, function(input)
      if input ~= nil then
        st.grep = vim.trim(input)
        st.cur_row = 1
        st.top_row = 1
        fetch_page(st, true)
      end
    end)
  end, "Global grep")

  -- Sorting & column layout
  map("s", function()
    local col = st.columns[st.cur_col]
    if col then
      st.sort_col = col.name
      st.sort_dir = "ASC"
      st.top_row = 1
      st.cur_row = 1
      fetch_page(st, false)
    end
  end, "Sort ascending")

  map("S", function()
    local col = st.columns[st.cur_col]
    if col then
      st.sort_col = col.name
      st.sort_dir = "DESC"
      st.top_row = 1
      st.cur_row = 1
      fetch_page(st, false)
    end
  end, "Sort descending")

  map("gp", function()
    local col = st.columns[st.cur_col]
    if col then
      st.pinned_cols[col.name] = not st.pinned_cols[col.name] or nil
      render_grid(st)
    end
  end, "Toggle pin column")

  map("gh", function()
    local col = st.columns[st.cur_col]
    if col then
      st.hidden_cols[col.name] = true
      move_col(1)
      render_grid(st)
    end
  end, "Hide column")

  map("gH", function()
    st.hidden_cols = {}
    render_grid(st)
  end, "Unhide all columns")

  map("gr", function()
    M.toggle_rainbow_columns(buf)
  end, "Toggle rainbow column colors")

  map("gz", function()
    M.toggle_zebra_rows(buf)
  end, "Toggle alternating row backgrounds")

  map("gc", function()
    local items = {}
    for idx, c in ipairs(st.columns) do
      items[#items + 1] = { idx = idx, label = string.format("#%d  %s  [%s]", idx, c.name, c.badge) }
    end
    vim.ui.select(items, {
      prompt = "Jump to Column",
      format_item = function(it) return it.label end,
    }, function(choice)
      if choice then
        st.hidden_cols[st.columns[choice.idx].name] = nil
        st.cur_col = choice.idx
        render_grid(st)
        refresh_footer(st)
      end
    end)
  end, "Fuzzy jump to column")

  -- JSON-specific: Flatten depth, UNNEST drill-down, Root switcher, Record card
  map("d", function()
    st.flatten_depth = math.min(6, (st.flatten_depth or 2) + 1)
    rebuild_and_fetch(st, {
      root_array = st.root_array,
      has_filename = st.has_filename,
      flatten_depth = st.flatten_depth,
      custom_sql = st.custom_sql,
    })
  end, "Increase STRUCT flatten depth")

  map("D", function()
    st.flatten_depth = math.max(0, (st.flatten_depth or 2) - 1)
    rebuild_and_fetch(st, {
      root_array = st.root_array,
      has_filename = st.has_filename,
      flatten_depth = st.flatten_depth,
      custom_sql = st.custom_sql,
    })
  end, "Decrease STRUCT flatten depth")

  local function do_unnest()
    local col = st.columns[st.cur_col]
    if not col or col.badge ~= "LIST" then
      vim.notify("super-json: Cursor is not on a LIST array column.", vim.log.levels.INFO)
      return
    end
    local snapshot_tbl = string.format("stack_lvl_%d", #st.view_stack + 1)
    st.session:query("CREATE OR REPLACE TEMP TABLE " .. snapshot_tbl .. " AS SELECT * FROM flat_data", function(r)
      if r.error then
        vim.notify("super-json: UNNEST snapshot failed: " .. r.error, vim.log.levels.ERROR)
        return
      end
      st.view_stack[#st.view_stack + 1] = {
        label = "UNNEST(" .. col.name .. ")",
        prev_custom_sql = st.custom_sql,
        prev_filters = vim.deepcopy(st.filters),
        prev_root = st.root_array,
      }
      local id = engine.sql_ident(col.name)
      local is_struct_list = tostring(col.dtype):match("^STRUCT%(.+%)%[%]$") ~= nil
      local unnest_sql
      if is_struct_list then
        unnest_sql = string.format("SELECT _item.* FROM (SELECT unnest(%s) AS _item FROM %s)", id, snapshot_tbl)
      else
        unnest_sql = string.format("SELECT * EXCLUDE (%s), unnest(%s) AS %s FROM %s", id, id, engine.sql_ident(col.name .. "_item"), snapshot_tbl)
      end
      st.custom_sql = unnest_sql
      st.filters = {}
      rebuild_and_fetch(st, {
        custom_sql = unnest_sql,
        flatten_depth = st.flatten_depth,
      })
    end)
  end

  map("u", do_unnest, "UNNEST array column into rows")

  map("<CR>", function()
    local col = st.columns[st.cur_col]
    local row = current_row_obj(st)
    if col and col.badge == "LIST" then
      do_unnest()
    elseif row then
      modals.open_record_card(row, st.columns, col)
    end
  end, "Drill down / UNNEST or inspect cell")

  map("<BS>", function()
    if #st.view_stack == 0 then
      return
    end
    local prev = table.remove(st.view_stack)
    st.custom_sql = prev.prev_custom_sql
    st.filters = prev.prev_filters or {}
    st.root_array = prev.prev_root
    rebuild_and_fetch(st, {
      root_array = st.root_array,
      has_filename = st.has_filename,
      flatten_depth = st.flatten_depth,
      custom_sql = st.custom_sql,
    })
  end, "Pop drill-down / UNNEST view")

  map("K", function()
    modals.open_record_card(current_row_obj(st), st.columns, st.columns[st.cur_col])
  end, "Inspect row / nested cell JSON")

  map("R", function()
    local roots = { { label = "$ (raw root table)", name = nil } }
    for _, ar in ipairs(st.array_roots or {}) do
      roots[#roots + 1] = { label = "$." .. ar.name .. " (UNNEST array)", name = ar.name }
    end
    vim.ui.select(roots, {
      prompt = "Select JSON Table Root",
      format_item = function(it) return it.label end,
    }, function(choice)
      if choice then
        st.view_stack = {}
        st.custom_sql = nil
        st.filters = {}
        st.root_array = choice.name
        rebuild_and_fetch(st, {
          root_array = st.root_array,
          has_filename = st.has_filename,
          flatten_depth = st.flatten_depth,
        })
      end
    end)
  end, "Switch JSON root array")

  -- Analytics & SQL
  map("gv", function()
    local col = st.columns[st.cur_col]
    if col then
      modals.open_frequency(st.session, col, st, function(flt)
        st.filters[col.name] = flt
        st.cur_row = 1
        st.top_row = 1
        fetch_page(st, true)
      end)
    end
  end, "Value frequencies / histogram")

  map("gs", function()
    modals.open_profile(st.session, st)
  end, "Dataset SUMMARIZE profile")

  map("gq", function()
    toggle_sql_bar(st)
  end, "Toggle inline DuckDB SQL bar above table")

  map("gQ", function()
    local names = {}
    for _, c in ipairs(st.columns) do
      names[#names + 1] = c.name
    end
    sql_ui.open_with_session(st.session, {
      col_hint = table.concat(names, ", "),
      on_promote = function(sess, sql)
        st.view_stack[#st.view_stack + 1] = {
          label = "SQL",
          prev_custom_sql = st.custom_sql,
          prev_filters = vim.deepcopy(st.filters),
          prev_root = st.root_array,
        }
        st.custom_sql = sql
        st.filters = {}
        rebuild_and_fetch(st, { custom_sql = sql, flatten_depth = st.flatten_depth })
      end,
    })
  end, "Open floating DuckDB SQL Playground")

  -- Direct Mouse Click Support:
  --   * Click column header (line 3) -> select column & open AutoFilter directly!
  --   * Right-click column header    -> toggle ASC/DESC sort on that column
  --   * Click top banner (line 1)    -> toggle inline SQL query bar
  --   * Click data cell (line >= 5)  -> move active crosshair to clicked cell
  --   * Double-click data cell       -> inspect row/cell JSON (or UNNEST if LIST)
  local function col_at_click(screen_col)
    for _, span in ipairs(st.col_click_spans or {}) do
      if screen_col >= span.start_col and screen_col <= span.end_col then
        return span.cidx, span.col
      end
    end
    return nil, nil
  end

  map("<LeftMouse>", function()
    local mp = vim.fn.getmousepos()
    if not mp or mp.winid ~= st.view_win then
      return
    end
    if mp.line == 1 then
      toggle_sql_bar(st)
      return
    end
    local cidx, col = col_at_click(mp.wincol)
    if mp.line == 3 and cidx and col then
      st.cur_col = cidx
      st.footer_stats = nil
      render_grid(st)
      refresh_footer(st)
      modals.open_autofilter(st.session, col, st, function(flt)
        st.filters[col.name] = flt
        st.cur_row = 1
        st.top_row = 1
        fetch_page(st, true)
      end)
      return
    end
    local rel_row = mp.line - 4
    if rel_row >= 1 and rel_row <= #(st.page_rows or {}) then
      st.cur_row = (st.top_row - 1) + rel_row
      if cidx then
        st.cur_col = cidx
        st.footer_stats = nil
      end
      render_grid(st)
      if cidx then
        refresh_footer(st)
      end
    end
  end, "Click header to filter, banner for SQL, cell to select")

  map("<RightMouse>", function()
    local mp = vim.fn.getmousepos()
    if not mp or mp.winid ~= st.view_win then
      return
    end
    if mp.line == 3 then
      local cidx, col = col_at_click(mp.wincol)
      if cidx and col then
        st.cur_col = cidx
        if st.sort_col == col.name and st.sort_dir == "ASC" then
          st.sort_dir = "DESC"
        else
          st.sort_col = col.name
          st.sort_dir = "ASC"
        end
        st.top_row = 1
        st.cur_row = 1
        fetch_page(st, true)
      end
    end
  end, "Right-click column header to toggle sort")

  map("<2-LeftMouse>", function()
    local mp = vim.fn.getmousepos()
    if not mp or mp.winid ~= st.view_win then
      return
    end
    local rel_row = mp.line - 4
    if rel_row >= 1 and rel_row <= #(st.page_rows or {}) then
      st.cur_row = (st.top_row - 1) + rel_row
      local cidx, col = col_at_click(mp.wincol)
      if cidx then
        st.cur_col = cidx
      end
      render_grid(st)
      if col and col.badge == "LIST" then
        do_unnest()
      else
        modals.open_record_card(current_row_obj(st), st.columns, st.columns[st.cur_col])
      end
    end
  end, "Double-click cell to inspect JSON or UNNEST")

  -- Yank & Export
  map("ym", function()
    local hdr = {}
    local sep = {}
    for _, c in ipairs(st.columns) do
      hdr[#hdr + 1] = c.name
      sep[#sep + 1] = "---"
    end
    local out = { "| " .. table.concat(hdr, " | ") .. " |", "| " .. table.concat(sep, " | ") .. " |" }
    for _, r in ipairs(st.page_rows or {}) do
      local vals = {}
      for _, c in ipairs(st.columns) do
        local txt = format_cell(r[c.name], c)
        vals[#vals + 1] = txt:gsub("|", "\\|")
      end
      out[#out + 1] = "| " .. table.concat(vals, " | ") .. " |"
    end
    local s = table.concat(out, "\n")
    vim.fn.setreg("+", s)
    vim.fn.setreg('"', s)
    vim.notify("super-json: Copied visible rows as Markdown table.", vim.log.levels.INFO)
  end, "Yank visible page as Markdown table")

  map("X", function()
    vim.ui.select({
      { fmt = "csv", label = "Export CSV (.csv)" },
      { fmt = "csv_super", label = "Export CSV & Open in super-csv.nvim" },
      { fmt = "parquet", label = "Export Parquet (.parquet)" },
      { fmt = "json", label = "Export JSON Array (.json)" },
    }, {
      prompt = "Export Filtered Dataset (DuckDB COPY TO)",
      format_item = function(it) return it.label end,
    }, function(choice)
      if not choice then
        return
      end
      local ext = choice.fmt == "csv_super" and "csv" or choice.fmt
      local def = vim.fn.tempname() .. "." .. ext
      vim.ui.input({ prompt = "Output path: ", default = def, completion = "file" }, function(path)
        if not path or vim.trim(path) == "" then
          return
        end
        local out_path = vim.fn.expand(vim.trim(path))
        views.export(st.session, ext, out_path, st, function(ok, err)
          if not ok then
            vim.notify("super-json: Export failed: " .. tostring(err), vim.log.levels.ERROR)
            return
          end
          vim.notify("super-json: Exported to " .. out_path, vim.log.levels.INFO)
          if choice.fmt == "csv_super" then
            vim.cmd("tabnew " .. vim.fn.fnameescape(out_path))
          end
        end)
      end)
    end)
  end, "Export via DuckDB COPY TO")

  map("?", function()
    help_ui.open("table")
  end, "Show Help & Examples")

  map("q", function()
    M.close(buf)
  end, "Close table view")
end

function M.close(view_buf)
  view_buf = view_buf or vim.api.nvim_get_current_buf()
  local st = active_sessions[view_buf]
  if not st then
    return
  end
  active_sessions[view_buf] = nil
  close_sql_bar(st)
  if st.session then
    pcall(function()
      st.session:close()
    end)
  end
  if st.view_win and vim.api.nvim_win_is_valid(st.view_win) then
    if #vim.api.nvim_tabpage_list_wins(0) > 1 then
      pcall(vim.api.nvim_win_close, st.view_win, true)
    else
      pcall(vim.cmd, "tabclose")
    end
  end
end

local function create_table_buffer(session, meta, opts)
  opts = opts or {}
  vim.cmd("tabnew")
  local view_win = vim.api.nvim_get_current_win()
  local view_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[view_buf].buftype = "nofile"
  vim.bo[view_buf].bufhidden = "wipe"
  vim.bo[view_buf].swapfile = false
  vim.bo[view_buf].filetype = "superjson-table"
  pcall(vim.api.nvim_buf_set_name, view_buf, "super-json://table/" .. meta.label)
  vim.api.nvim_win_set_buf(view_win, view_buf)
  vim.wo[view_win].number = false
  vim.wo[view_win].relativenumber = false
  vim.wo[view_win].signcolumn = "no"
  vim.wo[view_win].wrap = false
  vim.wo[view_win].cursorline = false

  local depth = (config.options.analytics and config.options.analytics.flatten_depth) or 2
  local st = {
    session = session,
    view_buf = view_buf,
    view_win = view_win,
    label = meta.label,
    root_array = opts.root_array ~= nil and opts.root_array or (meta.info and meta.info.default_root or nil),
    array_roots = meta.info and meta.info.array_roots or {},
    has_filename = meta.info and meta.info.has_filename or false,
    flatten_depth = depth,
    custom_sql = opts.custom_sql,
    view_stack = {},
    columns = {},
    col_widths = {},
    vis_cols = {},
    pinned_cols = {},
    hidden_cols = {},
    filters = {},
    grep = nil,
    sort_col = nil,
    sort_dir = "ASC",
    cur_row = 1,
    cur_col = 1,
    top_row = 1,
    left_col = 1,
    page_size = (config.options.analytics and config.options.analytics.page_size) or 30,
    total_rows = 0,
    filtered_rows = 0,
    page_rows = {},
    footer_stats = nil,
    last_ms = meta.elapsed_ms or 0,
    rainbow_columns = (config.options.analytics and config.options.analytics.rainbow_columns == true) or false,
    zebra_rows = not (config.options.analytics and config.options.analytics.zebra_rows == false),
    zebra_columns = not (config.options.analytics and config.options.analytics.zebra_columns == false),
  }

  active_sessions[view_buf] = st
  attach_keymaps(st)

  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = view_buf,
    once = true,
    callback = function()
      local s = active_sessions[view_buf]
      if s and s.session then
        pcall(function()
          s.session:close()
        end)
      end
      active_sessions[view_buf] = nil
    end,
  })

  rebuild_and_fetch(st, {
    root_array = st.root_array,
    has_filename = st.has_filename,
    flatten_depth = st.flatten_depth,
    custom_sql = st.custom_sql,
  })

  return st
end

---Open the current Neovim JSON/JSONL buffer in the CSV-style DuckDB 2D Table View.
function M.open_buffer(bufnr, root_array)
  if not engine.ensure_available() then
    return false
  end
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local session, err = engine.new_session()
  if not session then
    vim.notify("super-json: " .. tostring(err), vim.log.levels.ERROR)
    return false
  end
  sources.load_buffer(session, bufnr, function(meta, lerr)
    if lerr then
      session:close()
      vim.notify("super-json: Failed to load JSON in DuckDB: " .. lerr, vim.log.levels.ERROR)
      return
    end
    create_table_buffer(session, meta, { root_array = root_array })
  end)
  return true
end

---Open a file, directory (recursive JSON/JSONL), or glob pattern in the DuckDB 2D Table View.
function M.open_path_or_glob(target, pattern)
  if not engine.ensure_available() then
    return false
  end
  local session, err = engine.new_session()
  if not session then
    vim.notify("super-json: " .. tostring(err), vim.log.levels.ERROR)
    return false
  end
  sources.load_path_or_glob(session, target, {
    pattern = pattern,
    callback = function(meta, lerr)
      if lerr then
        session:close()
        vim.notify("super-json: " .. lerr, vim.log.levels.ERROR)
        return
      end
      create_table_buffer(session, meta, {})
    end,
  })
  return true
end

---Open a custom DuckDB SQL query result in a new 2D Table View (promoted from SQL Playground).
function M.open_custom_sql(session, label, sql)
  return create_table_buffer(session, { label = label or "SQL Result", info = {} }, { custom_sql = sql })
end

---Open DuckDB SUMMARIZE profile directly for the current JSON buffer or active table view.
function M.profile_current(bufnr)
  local cur_buf = bufnr or vim.api.nvim_get_current_buf()
  local active = active_sessions[cur_buf]
  if active then
    modals.open_profile(active.session, active)
    return true
  end
  if not engine.ensure_available() then
    return false
  end
  local session, err = engine.new_session()
  if not session then
    vim.notify("super-json: " .. tostring(err), vim.log.levels.ERROR)
    return false
  end
  sources.load_buffer(session, cur_buf, function(meta, lerr)
    if lerr then
      session:close()
      vim.notify("super-json: " .. lerr, vim.log.levels.ERROR)
      return
    end
    local depth = (config.options.analytics and config.options.analytics.flatten_depth) or 2
    views.build_active_views(session, {
      root_array = meta.info.default_root,
      has_filename = meta.info.has_filename,
      flatten_depth = depth,
    }, function(vinfo, verr)
      if verr then
        session:close()
        vim.notify("super-json: " .. verr, vim.log.levels.ERROR)
        return
      end
      modals.open_profile(session, { filters = {}, grep = nil, columns = vinfo.columns })
      -- Close transient session once query finishes
      vim.defer_fn(function()
        pcall(function()
          session:close()
        end)
      end, 5000)
    end)
  end)
  return true
end

---Toggle rainbow column colors on the active Table View buffer.
function M.toggle_rainbow_columns(view_buf)
  local st = active_sessions[view_buf or vim.api.nvim_get_current_buf()]
  if not st then
    return nil
  end
  st.rainbow_columns = not st.rainbow_columns
  render_grid(st)
  vim.notify("super-json: Rainbow columns " .. (st.rainbow_columns and "ON" or "OFF"), vim.log.levels.INFO)
  return st.rainbow_columns
end

---Toggle alternating row background shading on the active Table View buffer.
function M.toggle_zebra_rows(view_buf)
  local st = active_sessions[view_buf or vim.api.nvim_get_current_buf()]
  if not st then
    return nil
  end
  st.zebra_rows = not st.zebra_rows
  render_grid(st)
  vim.notify("super-json: Alternating row shading " .. (st.zebra_rows and "ON" or "OFF"), vim.log.levels.INFO)
  return st.zebra_rows
end

---Get the active Table View state for the current buffer (if any).
function M.get_active_state(bufnr)
  return active_sessions[bufnr or vim.api.nvim_get_current_buf()]
end

return M

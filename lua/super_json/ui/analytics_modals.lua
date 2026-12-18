-- Pure-Lua floating analytics modals:
--   1. Excel-style Column AutoFilter (distinct value checklist + custom condition expression)
--   2. Value Frequency / Group-By Histogram (<CR> filters table)
--   3. DuckDB Native SUMMARIZE Dataset Profile
--   4. Vertical Record / Nested JSON Cell Card

local views = require("super_json.core.duckdb.views")
local formatter = require("super_json.core.formatter")
local help_ui = require("super_json.ui.help")

local M = {}

local function open_float(lines, opts)
  opts = opts or {}
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  if opts.filetype then
    vim.bo[buf].filetype = opts.filetype
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local w = math.min(opts.width or 84, math.floor(vim.o.columns * 0.88))
  local h = math.min(opts.height or math.max(8, #lines + 1), math.floor(vim.o.lines * 0.8))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = w,
    height = h,
    row = math.floor((vim.o.lines - h) / 2),
    col = math.floor((vim.o.columns - w) / 2),
    style = "minimal",
    border = "rounded",
    title = opts.title or " SuperJson Analytics ",
    title_pos = "center",
  })
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = opts.wrap == true

  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
  vim.keymap.set("n", "q", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "<Esc>", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "?", function()
    help_ui.open(opts.help_topic or "autofilter")
  end, { buffer = buf, silent = true })
  return buf, win, close
end

local function fmt_val(v, max_len)
  if v == nil or v == vim.NIL then
    return "<NULL>"
  end
  local s = tostring(v):gsub("[\r\n]+", " ")
  if max_len and #s > max_len then
    return s:sub(1, max_len - 1) .. "…"
  end
  return s
end

local function pad_right(s, w)
  local dw = vim.fn.strdisplaywidth(s)
  if dw >= w then
    return s
  end
  return s .. string.rep(" ", w - dw)
end

local function pad_left(s, w)
  local dw = vim.fn.strdisplaywidth(s)
  if dw >= w then
    return s
  end
  return string.rep(" ", w - dw) .. s
end

---1. Excel-style Column AutoFilter popup (multi-select distinct values + custom condition).
function M.open_autofilter(session, col_meta, state, on_apply)
  views.value_frequencies(session, col_meta, state, 100, function(rows, err)
    if err then
      vim.notify("super-json: AutoFilter error: " .. err, vim.log.levels.ERROR)
      return
    end
    local total = 0
    for _, r in ipairs(rows) do
      total = total + (tonumber(r.cnt) or 0)
    end

    local selected = {}
    local existing = state.filters and state.filters[col_meta.name]
    if existing and existing.op == "in" and type(existing.values) == "table" then
      for _, v in ipairs(existing.values) do
        selected[tostring(v)] = true
      end
    end

    local items = {}
    for _, r in ipairs(rows) do
      local key = (r.val == nil or r.val == vim.NIL) and "__NULL__" or tostring(r.val)
      items[#items + 1] = {
        key = key,
        label = fmt_val(r.val, 40),
        cnt = tonumber(r.cnt) or 0,
      }
    end

    local header_lines = 3
    local function build_lines()
      local out = {
        "  <Space> toggle │ <CR> apply │ e expression (>100, ~regex, null) │ a all │ c clear │ ? help │ q quit",
        "  " .. string.rep("─", 78),
        string.format("  %-4s %-42s %10s %8s", "Sel", "Value", "Count", "%"),
      }
      for _, it in ipairs(items) do
        local mark = selected[it.key] and "[x]" or "[ ]"
        local pct = total > 0 and (it.cnt * 100.0 / total) or 0
        out[#out + 1] = string.format("  %s  %-42s %10d %7.1f%%", mark, it.label, it.cnt, pct)
      end
      return out
    end

    local buf, win, close = open_float(build_lines(), {
      width = 86,
      height = math.min(28, #items + 5),
      title = string.format(" 󰈲 AutoFilter: %s (%s) ", col_meta.name, col_meta.badge),
    })

    local function redraw()
      if not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      local cur = vim.api.nvim_win_get_cursor(win)
      vim.bo[buf].modifiable = true
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, build_lines())
      vim.bo[buf].modifiable = false
      pcall(vim.api.nvim_win_set_cursor, win, cur)
    end

    pcall(vim.api.nvim_win_set_cursor, win, { math.min(header_lines + 1, #items + header_lines), 0 })

    vim.keymap.set("n", "<Space>", function()
      local idx = vim.api.nvim_win_get_cursor(win)[1] - header_lines
      local it = items[idx]
      if it then
        selected[it.key] = not selected[it.key]
        redraw()
      end
    end, { buffer = buf, silent = true })

    vim.keymap.set("n", "a", function()
      for _, it in ipairs(items) do
        selected[it.key] = true
      end
      redraw()
    end, { buffer = buf, silent = true })

    vim.keymap.set("n", "c", function()
      selected = {}
      redraw()
    end, { buffer = buf, silent = true })

    vim.keymap.set("n", "e", function()
      close()
      vim.ui.input({ prompt = string.format("Filter '%s' (e.g. >100, !=foo, ~^CL, null, text): ", col_meta.name) }, function(input)
        if input == nil then
          return
        end
        local parsed = views.parse_filter_expr(input)
        on_apply(parsed)
      end)
    end, { buffer = buf, silent = true })

    vim.keymap.set("n", "<CR>", function()
      local vals = {}
      for _, it in ipairs(items) do
        if selected[it.key] then
          vals[#vals + 1] = it.key
        end
      end
      if #vals == 0 then
        -- If nothing checked, filter to the single highlighted row!
        local idx = vim.api.nvim_win_get_cursor(win)[1] - header_lines
        local it = items[idx]
        if it then
          vals = { it.key }
        end
      end
      close()
      if #vals > 0 then
        on_apply({ op = "in", values = vals })
      else
        on_apply(nil)
      end
    end, { buffer = buf, silent = true })
  end)
end

---2. Value Frequency / Group-By Histogram popup (<CR> applies filter for selected bucket).
function M.open_frequency(session, col_meta, state, on_select)
  views.value_frequencies(session, col_meta, state, 100, function(rows, err)
    if err then
      vim.notify("super-json: Frequency query error: " .. err, vim.log.levels.ERROR)
      return
    end
    local total = 0
    local max_cnt = 1
    for _, r in ipairs(rows) do
      local c = tonumber(r.cnt) or 0
      total = total + c
      if c > max_cnt then
        max_cnt = c
      end
    end

    local lines = {
      "  <CR> filter grid to value │ y yank table │ ? help │ q close",
      "  " .. string.rep("─", 82),
      string.format("  %-34s %10s %8s  %s", "Value", "Count", "%", "Distribution"),
    }
    local keys = {}
    for _, r in ipairs(rows) do
      local c = tonumber(r.cnt) or 0
      local pct = total > 0 and (c * 100.0 / total) or 0
      local bar_len = math.max(1, math.floor((c / max_cnt) * 24 + 0.5))
      local bar = string.rep("█", bar_len)
      local key = (r.val == nil or r.val == vim.NIL) and "__NULL__" or tostring(r.val)
      keys[#keys + 1] = key
      lines[#lines + 1] = string.format("  %-34s %10d %7.1f%%  %s", fmt_val(r.val, 34), c, pct, bar)
    end

    local buf, win, close = open_float(lines, {
      width = 88,
      height = math.min(30, #lines + 1),
      title = string.format(" 📊 Value Frequencies: %s (Top %d, Total %d) ", col_meta.name, #rows, total),
    })

    pcall(vim.api.nvim_win_set_cursor, win, { math.min(4, #lines), 0 })

    vim.keymap.set("n", "<CR>", function()
      local idx = vim.api.nvim_win_get_cursor(win)[1] - 3
      local key = keys[idx]
      if key and on_select then
        close()
        if key == "__NULL__" then
          on_select({ op = "is_null" })
        else
          on_select({ op = "=", value = key })
        end
      end
    end, { buffer = buf, silent = true })

    vim.keymap.set("n", "y", function()
      vim.fn.setreg("+", table.concat(lines, "\n"))
      vim.fn.setreg('"', table.concat(lines, "\n"))
      vim.notify("super-json: Copied frequency table to clipboard.", vim.log.levels.INFO)
    end, { buffer = buf, silent = true })
  end)
end

---3. DuckDB Native SUMMARIZE Dataset Profile Dashboard.
function M.open_profile(session, state)
  views.summarize(session, state, function(rows, err, elapsed_ms)
    if err then
      vim.notify("super-json: SUMMARIZE failed: " .. err, vim.log.levels.ERROR)
      return
    end

    local cols = {
      { key = "column_name", title = "Column", width = 22, align = "left" },
      { key = "column_type", title = "Type", width = 12, align = "left" },
      { key = "count", title = "Rows", width = 8, align = "right" },
      { key = "null_percentage", title = "Null%", width = 7, align = "right" },
      { key = "approx_unique", title = "Unique", width = 8, align = "right" },
      { key = "min", title = "Min", width = 14, align = "right" },
      { key = "q50", title = "Median", width = 12, align = "right" },
      { key = "avg", title = "Avg", width = 12, align = "right" },
      { key = "std", title = "StdDev", width = 11, align = "right" },
      { key = "max", title = "Max", width = 14, align = "right" },
    }

    local function format_num_or_str(v, w)
      if v == nil or v == vim.NIL then
        return "—"
      end
      local num = tonumber(v)
      if num and tostring(v):find("%.") then
        return fmt_val(string.format("%.2f", num), w)
      end
      return fmt_val(v, w)
    end

    local hdr_parts = {}
    local sep_parts = {}
    for _, c in ipairs(cols) do
      hdr_parts[#hdr_parts + 1] = c.align == "right" and pad_left(c.title, c.width) or pad_right(c.title, c.width)
      sep_parts[#sep_parts + 1] = string.rep("─", c.width)
    end

    local lines = {
      string.format("  󰆼 DuckDB SUMMARIZE — %d column(s) profiled in %.1f ms │ y yank │ ? help │ q close", #rows, elapsed_ms or 0),
      "  " .. table.concat(sep_parts, "─┼─"),
      "  " .. table.concat(hdr_parts, " │ "),
      "  " .. table.concat(sep_parts, "─┼─"),
    }

    for _, r in ipairs(rows) do
      local parts = {}
      for _, c in ipairs(cols) do
        local raw = r[c.key]
        local txt
        if c.key == "column_type" then
          local badge = views.classify_type(raw)
          txt = fmt_val(badge .. " (" .. tostring(raw or ""):sub(1, 7) .. ")", c.width)
          if #tostring(raw or "") <= c.width then
            txt = fmt_val(raw, c.width)
          end
        elseif c.key == "null_percentage" and raw ~= nil and raw ~= vim.NIL then
          txt = fmt_val(tostring(raw) .. "%", c.width)
        elseif c.key == "avg" or c.key == "std" or c.key == "q50" then
          txt = format_num_or_str(raw, c.width)
        else
          txt = fmt_val(raw, c.width)
        end
        parts[#parts + 1] = c.align == "right" and pad_left(txt, c.width) or pad_right(txt, c.width)
      end
      lines[#lines + 1] = "  " .. table.concat(parts, " │ ")
    end

    local buf = open_float(lines, {
      width = math.min(156, math.floor(vim.o.columns * 0.94)),
      height = math.min(34, #lines + 2),
      title = " 󰆼 Dataset Statistical Profile (DuckDB SUMMARIZE) ",
    })

    vim.keymap.set("n", "y", function()
      vim.fn.setreg("+", table.concat(lines, "\n"))
      vim.fn.setreg('"', table.concat(lines, "\n"))
      vim.notify("super-json: Copied dataset profile to clipboard.", vim.log.levels.INFO)
    end, { buffer = buf, silent = true })
  end)
end

---4. Vertical Record / Nested JSON Cell Card.
function M.open_record_card(row, columns, focus_col)
  if not row then
    return
  end
  local lines = {}
  local title = " 󰘦 Record Inspector "
  local ft = "json"

  if focus_col and focus_col.is_nested and row[focus_col.name] and row[focus_col.name] ~= vim.NIL then
    title = " 󰘦 Nested Cell: " .. focus_col.name .. " (" .. focus_col.badge .. ") "
    local raw = tostring(row[focus_col.name])
    local pretty = formatter.format(raw, { indent = 2 })
    lines = vim.split(pretty or raw, "\n", { plain = true })
  else
    -- Pretty-print the full row as JSON
    local obj = {}
    local key_order = {}
    for _, c in ipairs(columns) do
      local v = row[c.name]
      if c.is_nested and type(v) == "string" then
        local ok, dec = pcall(vim.json.decode, v)
        obj[c.name] = ok and dec or v
      else
        obj[c.name] = v
      end
      key_order[#key_order + 1] = c.name
    end
    local ordered = formatter.as_object(obj, key_order)
    local json_text = formatter.encode_lua(ordered, { indent = 2 })
    lines = vim.split(json_text, "\n", { plain = true })
  end

  local buf = open_float(lines, {
    width = 88,
    height = math.min(32, #lines + 2),
    filetype = ft,
    title = title .. "│ y yank │ q close ",
  })

  vim.keymap.set("n", "y", function()
    local text = table.concat(lines, "\n")
    vim.fn.setreg("+", text)
    vim.fn.setreg('"', text)
    vim.notify("super-json: Copied record JSON to clipboard.", vim.log.levels.INFO)
  end, { buffer = buf, silent = true })
end

return M

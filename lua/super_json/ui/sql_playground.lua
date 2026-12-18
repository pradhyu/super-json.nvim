-- Pure-Lua 2-pane floating Live DuckDB SQL Analytics Playground.
-- Query `flat_data` and `raw_data` with full DuckDB SQL (PIVOT, UNNEST, QUALIFY, window functions).

local config = require("super_json.config")
local engine = require("super_json.core.duckdb.engine")
local sources = require("super_json.core.duckdb.sources")
local views = require("super_json.core.duckdb.views")
local formatter = require("super_json.core.formatter")
local help_ui = require("super_json.ui.help")

local M = {}

local history = { "SELECT * FROM flat_data LIMIT 50" }
local history_idx = 1

local state = {
  session = nil,
  owns_session = false,
  prompt_buf = nil,
  prompt_win = nil,
  out_buf = nil,
  out_win = nil,
  mode = "table", -- "table" | "json"
  last_rows = nil,
  last_sql = "",
  last_output = "",
  timer = nil,
  on_promote = nil,
}

local function close_playground()
  if state.timer then
    state.timer:stop()
    state.timer:close()
    state.timer = nil
  end
  if state.prompt_win and vim.api.nvim_win_is_valid(state.prompt_win) then
    pcall(vim.api.nvim_win_close, state.prompt_win, true)
  end
  if state.out_win and vim.api.nvim_win_is_valid(state.out_win) then
    pcall(vim.api.nvim_win_close, state.out_win, true)
  end
  if state.owns_session and state.session then
    pcall(function()
      state.session:close()
    end)
  end
  state.prompt_win = nil
  state.out_win = nil
  state.prompt_buf = nil
  state.out_buf = nil
  state.session = nil
  state.owns_session = false
end

local function format_ascii_table(rows)
  if not rows or #rows == 0 then
    return "(0 rows)"
  end
  local col_names = {}
  local seen = {}
  for k in pairs(rows[1]) do
    if not seen[k] then
      seen[k] = true
      col_names[#col_names + 1] = k
    end
  end
  table.sort(col_names)

  local widths = {}
  for _, c in ipairs(col_names) do
    widths[c] = math.min(32, math.max(3, vim.fn.strdisplaywidth(c)))
  end
  local max_rows = math.min(#rows, 200)
  for r = 1, max_rows do
    for _, c in ipairs(col_names) do
      local v = rows[r][c]
      local s = (v == nil or v == vim.NIL) and "NULL" or tostring(v):gsub("[\r\n]+", " ")
      widths[c] = math.min(32, math.max(widths[c], vim.fn.strdisplaywidth(s)))
    end
  end

  local function pad(s, w)
    local dw = vim.fn.strdisplaywidth(s)
    if dw > w then
      return s:sub(1, math.max(1, w - 1)) .. "…"
    end
    return s .. string.rep(" ", w - dw)
  end

  local sep_parts, hdr_parts = {}, {}
  for _, c in ipairs(col_names) do
    sep_parts[#sep_parts + 1] = string.rep("─", widths[c])
    hdr_parts[#hdr_parts + 1] = pad(c, widths[c])
  end

  local lines = {
    "┌─" .. table.concat(sep_parts, "─┬─") .. "─┐",
    "│ " .. table.concat(hdr_parts, " │ ") .. " │",
    "├─" .. table.concat(sep_parts, "─┼─") .. "─┤",
  }
  for r = 1, max_rows do
    local parts = {}
    for _, c in ipairs(col_names) do
      local v = rows[r][c]
      local s = (v == nil or v == vim.NIL) and "NULL" or tostring(v):gsub("[\r\n]+", " ")
      parts[#parts + 1] = pad(s, widths[c])
    end
    lines[#lines + 1] = "│ " .. table.concat(parts, " │ ") .. " │"
  end
  lines[#lines + 1] = "└─" .. table.concat(sep_parts, "─┴─") .. "─┘"
  if #rows > max_rows then
    lines[#lines + 1] = string.format("... (%d more rows — press <C-o> to open in virtualized 2D table view)", #rows - max_rows)
  end
  return table.concat(lines, "\n")
end

local function render_output(rows, err, elapsed_ms)
  if not state.out_buf or not vim.api.nvim_buf_is_valid(state.out_buf) then
    return
  end
  local text
  local ft = "text"
  if err then
    text = "DuckDB SQL Error:\n\n" .. err
  else
    state.last_rows = rows or {}
    if state.mode == "json" then
      text = formatter.encode_lua(formatter.as_array(state.last_rows, #state.last_rows), { indent = 2 })
      ft = "json"
    else
      text = format_ascii_table(state.last_rows)
    end
    state.last_output = text
  end

  vim.bo[state.out_buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.out_buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
  vim.bo[state.out_buf].modifiable = false
  vim.bo[state.out_buf].filetype = ft

  if state.out_win and vim.api.nvim_win_is_valid(state.out_win) then
    local badge = err and " ⚠ Error "
      or string.format(" ✓ %d rows in %.1f ms [%s] ", #(rows or {}), elapsed_ms or 0, state.mode:upper())
    pcall(vim.api.nvim_win_set_config, state.out_win, {
      title = " Output —" .. badge .. "│ <C-t>/<C-j> view │ <C-o> table │ <C-y> yank │ <C-w> export │ ? help │ q close ",
      title_pos = "center",
    })
  end
end

local function run_now()
  if not state.prompt_buf or not vim.api.nvim_buf_is_valid(state.prompt_buf) or not state.session then
    return
  end
  local sql = vim.trim(table.concat(vim.api.nvim_buf_get_lines(state.prompt_buf, 0, -1, false), "\n"))
  if sql == "" then
    return
  end
  state.last_sql = sql
  state.session:query(sql, function(res)
    render_output(res.rows, res.error, res.elapsed_ms)
  end)
end

local function schedule_run()
  if state.timer then
    state.timer:stop()
  else
    state.timer = vim.uv.new_timer()
  end
  local delay = (config.options.analytics and config.options.analytics.sql_debounce_ms) or 180
  state.timer:start(delay, 0, vim.schedule_wrap(run_now))
end

local function mount_windows(session, owns_session, initial_sql, col_hint, on_promote)
  close_playground()
  state.session = session
  state.owns_session = owns_session
  state.on_promote = on_promote
  state.mode = "table"

  local total_w = math.min(math.floor(vim.o.columns * 0.88), 140)
  local total_h = math.min(math.floor(vim.o.lines * 0.82), 40)
  local start_col = math.floor((vim.o.columns - total_w) / 2)
  local start_row = math.floor((vim.o.lines - total_h) / 2)
  local prompt_h = 4

  state.prompt_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[state.prompt_buf].buftype = "nofile"
  vim.bo[state.prompt_buf].bufhidden = "wipe"
  vim.bo[state.prompt_buf].swapfile = false
  vim.bo[state.prompt_buf].filetype = "sql"
  local init_q = initial_sql or history[#history] or "SELECT * FROM flat_data LIMIT 50"
  vim.api.nvim_buf_set_lines(state.prompt_buf, 0, -1, false, vim.split(init_q, "\n", { plain = true }))

  local hint = col_hint and (" │ cols: " .. col_hint) or ""
  if #hint > 64 then
    hint = hint:sub(1, 61) .. "…"
  end

  state.prompt_win = vim.api.nvim_open_win(state.prompt_buf, true, {
    relative = "editor",
    width = total_w,
    height = prompt_h,
    row = start_row,
    col = start_col,
    style = "minimal",
    border = "rounded",
    title = " 󰆼 DuckDB SQL (tables: flat_data, raw_data" .. hint .. ") ",
    title_pos = "left",
  })

  state.out_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[state.out_buf].buftype = "nofile"
  vim.bo[state.out_buf].bufhidden = "wipe"
  vim.bo[state.out_buf].swapfile = false
  vim.bo[state.out_buf].modifiable = false

  state.out_win = vim.api.nvim_open_win(state.out_buf, false, {
    relative = "editor",
    width = total_w,
    height = math.max(10, total_h - prompt_h - 3),
    row = start_row + prompt_h + 2,
    col = start_col,
    style = "minimal",
    border = "rounded",
    title = " Output ",
    title_pos = "center",
  })
  vim.wo[state.out_win].wrap = false

  local grp = vim.api.nvim_create_augroup("SuperJsonSqlPlayground", { clear = true })
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = grp,
    buffer = state.prompt_buf,
    callback = schedule_run,
  })

  local function push_history(q)
    if q ~= "" and history[#history] ~= q then
      history[#history + 1] = q
      history_idx = #history
    end
  end

  for _, b in ipairs({ state.prompt_buf, state.out_buf }) do
    vim.keymap.set("n", "?", function() help_ui.open("sql") end, { buffer = b, silent = true })
    vim.keymap.set("i", "<F1>", function() help_ui.open("sql") end, { buffer = b, silent = true })
    vim.keymap.set("n", "q", close_playground, { buffer = b, silent = true })
    vim.keymap.set("n", "<Esc>", close_playground, { buffer = b, silent = true })
    vim.keymap.set({ "n", "i" }, "<C-t>", function()
      state.mode = "table"
      render_output(state.last_rows, nil, 0)
    end, { buffer = b, silent = true })
    vim.keymap.set({ "n", "i" }, "<C-j>", function()
      state.mode = "json"
      render_output(state.last_rows, nil, 0)
    end, { buffer = b, silent = true })
    vim.keymap.set({ "n", "i" }, "<C-y>", function()
      vim.fn.setreg("+", state.last_output)
      vim.fn.setreg('"', state.last_output)
      vim.notify("super-json: Copied SQL output to clipboard.", vim.log.levels.INFO)
    end, { buffer = b, silent = true })
    vim.keymap.set({ "n", "i" }, "<C-o>", function()
      local sql = state.last_sql
      local sess = state.session
      local promote_cb = state.on_promote
      if sql ~= "" and promote_cb then
        state.owns_session = false -- transfer ownership
        close_playground()
        promote_cb(sess, sql)
      end
    end, { buffer = b, silent = true })
    vim.keymap.set({ "n", "i" }, "<C-w>", function()
      local sql = state.last_sql:gsub(";%s*$", "")
      local sess = state.session
      if sql == "" or not sess then
        return
      end
      vim.ui.input({ prompt = "Export query result to (.csv / .parquet / .json): ", completion = "file" }, function(path)
        if not path or vim.trim(path) == "" then
          return
        end
        local p = vim.fn.expand(vim.trim(path))
        local opts_str = "(FORMAT CSV, HEADER true)"
        if p:lower():match("%.parquet$") then
          opts_str = "(FORMAT PARQUET)"
        elseif p:lower():match("%.json$") then
          opts_str = "(FORMAT JSON, ARRAY true)"
        end
        sess:query(string.format("COPY (%s) TO %s %s", sql, engine.sql_str(p), opts_str), function(res)
          if res.error then
            vim.notify("super-json: Export failed: " .. res.error, vim.log.levels.ERROR)
          else
            vim.notify("super-json: Exported query result to " .. p, vim.log.levels.INFO)
          end
        end)
      end)
    end, { buffer = b, silent = true })
  end

  vim.keymap.set("n", "<CR>", function()
    local q = vim.trim(table.concat(vim.api.nvim_buf_get_lines(state.prompt_buf, 0, -1, false), "\n"))
    push_history(q)
    run_now()
  end, { buffer = state.prompt_buf, silent = true })

  vim.keymap.set({ "n", "i" }, "<Tab>", function()
    if state.out_win and vim.api.nvim_win_is_valid(state.out_win) then
      vim.api.nvim_set_current_win(state.out_win)
    end
  end, { buffer = state.prompt_buf, silent = true })

  vim.keymap.set("n", "<Tab>", function()
    if state.prompt_win and vim.api.nvim_win_is_valid(state.prompt_win) then
      vim.api.nvim_set_current_win(state.prompt_win)
    end
  end, { buffer = state.out_buf, silent = true })

  vim.keymap.set("i", "<C-p>", function()
    if history_idx > 1 then
      history_idx = history_idx - 1
      vim.api.nvim_buf_set_lines(state.prompt_buf, 0, -1, false, vim.split(history[history_idx], "\n", { plain = true }))
      schedule_run()
    end
  end, { buffer = state.prompt_buf, silent = true })

  vim.keymap.set("i", "<C-n>", function()
    if history_idx < #history then
      history_idx = history_idx + 1
      vim.api.nvim_buf_set_lines(state.prompt_buf, 0, -1, false, vim.split(history[history_idx], "\n", { plain = true }))
      schedule_run()
    end
  end, { buffer = state.prompt_buf, silent = true })

  run_now()
end

---Open the SQL playground bound to an existing DuckDB session (e.g. from Table View).
function M.open_with_session(session, opts)
  opts = opts or {}
  mount_windows(session, false, opts.initial_sql, opts.col_hint, opts.on_promote)
end

---Open a standalone SQL playground for the current JSON/JSONL buffer.
function M.open_for_buffer(bufnr, initial_sql)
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
      vim.notify("super-json: Failed to load buffer into DuckDB: " .. lerr, vim.log.levels.ERROR)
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
      local names = {}
      for _, c in ipairs(vinfo.columns) do
        names[#names + 1] = c.name
      end
      mount_windows(session, true, initial_sql, table.concat(names, ", "), function(sess, sql)
        require("super_json.ui.table_view").open_custom_sql(sess, meta.label .. " (SQL)", sql)
      end)
    end)
  end)
  return true
end

M.close = close_playground

return M

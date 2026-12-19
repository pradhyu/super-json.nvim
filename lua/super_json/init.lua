-- super-json.nvim — Full JSON Workbench + Markdown-to-JSON for Neovim (>= 0.10)

local config = require("super_json.config")
local parser = require("super_json.core.parser")
local formatter = require("super_json.core.formatter")
local jsonpath = require("super_json.core.jsonpath")
local schema_mod = require("super_json.core.schema")
local md_to_json = require("super_json.core.md_to_json")
local jq_core = require("super_json.core.jq")
local diff_core = require("super_json.core.diff")
local tree_ui = require("super_json.ui.tree")
local jq_ui = require("super_json.ui.jq_playground")
local md_ui = require("super_json.ui.md_preview")
local inspector_ui = require("super_json.ui.inspector")
local breadcrumb_ui = require("super_json.ui.breadcrumb")
local editor_hl = require("super_json.ui.editor_hl")
local table_ui = require("super_json.ui.table_view")
local sql_ui = require("super_json.ui.sql_playground")
local help_ui = require("super_json.ui.help")
local duckdb_engine = require("super_json.core.duckdb.engine")
local duckdb_sources = require("super_json.core.duckdb.sources")
local duckdb_views = require("super_json.core.duckdb.views")

local M = {}

M._initialized = false

local function get_buf_text(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  return table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n"), bufnr
end

local function set_buf_text(bufnr, text)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, vim.split(text, "\n", { plain = true }))
end

---Format / prettify the current JSON buffer.
function M.format(opts)
  opts = opts or {}
  local src, bufnr = get_buf_text(opts.bufnr)
  local formatted, err = formatter.format(src, {
    indent = opts.indent ~= nil and opts.indent or config.options.indent,
    sort_keys = opts.sort_keys ~= nil and opts.sort_keys or config.options.sort_keys,
  })
  if err then
    schema_mod.set_diagnostics(bufnr, nil, err, nil)
    vim.notify(string.format("super-json: Parse error at L%d:%d: %s", err.line, err.col, err.message), vim.log.levels.ERROR)
    return false
  end
  schema_mod.clear_diagnostics(bufnr)
  set_buf_text(bufnr, formatted)
  vim.notify(opts.sort_keys and "super-json: Formatted & sorted JSON keys." or "super-json: Formatted JSON.", vim.log.levels.INFO)
  return true
end

---Minify the current JSON buffer to a single line.
function M.minify(bufnr)
  local src, target = get_buf_text(bufnr)
  local minified, err = formatter.minify(src)
  if err then
    schema_mod.set_diagnostics(target, nil, err, nil)
    vim.notify(string.format("super-json: Parse error at L%d:%d: %s", err.line, err.col, err.message), vim.log.levels.ERROR)
    return false
  end
  schema_mod.clear_diagnostics(target)
  set_buf_text(target, minified)
  vim.notify("super-json: Minified JSON.", vim.log.levels.INFO)
  return true
end

---Recursively sort all JSON object keys alphabetically.
function M.sort_keys(bufnr)
  return M.format({ bufnr = bufnr, sort_keys = true })
end

---Escape buffer contents into a JSON string literal.
function M.escape(bufnr)
  local src, target = get_buf_text(bufnr)
  set_buf_text(target, formatter.escape(src))
  vim.notify("super-json: Escaped content into JSON string.", vim.log.levels.INFO)
  return true
end

---Unescape a JSON string literal back into raw text.
function M.unescape(bufnr)
  local src, target = get_buf_text(bufnr)
  local raw, err = formatter.unescape(src)
  if err then
    vim.notify("super-json: Unescape failed: " .. err.message, vim.log.levels.ERROR)
    return false
  end
  set_buf_text(target, raw)
  vim.notify("super-json: Unescaped JSON string.", vim.log.levels.INFO)
  return true
end

---Validate JSON syntax and optional external JSON Schema file.
function M.validate(schema_path, bufnr)
  local src, target = get_buf_text(bufnr)
  local ast, err = parser.parse(src)
  if err then
    schema_mod.set_diagnostics(target, nil, err, nil)
    vim.notify(string.format("super-json: Invalid JSON at L%d:%d: %s", err.line, err.col, err.message), vim.log.levels.ERROR)
    return false, { err.message }
  end

  -- Check inline "$schema" local path or explicit schema_path
  local resolved_schema = schema_path
  if (not resolved_schema or resolved_schema == "") and ast.type == "object" and ast.map["$schema"] and ast.map["$schema"].type == "string" then
    local candidate = ast.map["$schema"].value
    if not candidate:match("^https?://") then
      local dir = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(target), ":h")
      local full = dir .. "/" .. candidate
      if vim.fn.filereadable(full) == 1 then
        resolved_schema = full
      elseif vim.fn.filereadable(candidate) == 1 then
        resolved_schema = candidate
      end
    end
  end

  if resolved_schema and resolved_schema ~= "" then
    if vim.fn.filereadable(resolved_schema) ~= 1 then
      vim.notify("super-json: Schema file not readable: " .. resolved_schema, vim.log.levels.ERROR)
      return false, { "Schema file not readable" }
    end
    local schema_text = table.concat(vim.fn.readfile(resolved_schema), "\n")
    local ok, schema_tbl = pcall(vim.json.decode, schema_text)
    if not ok or type(schema_tbl) ~= "table" then
      vim.notify("super-json: Failed to parse schema file: " .. resolved_schema, vim.log.levels.ERROR)
      return false, { "Invalid schema JSON" }
    end
    local lua_data = parser.ast_to_lua(ast)
    local valid, errs = schema_mod.validate(lua_data, schema_tbl)
    if not valid then
      schema_mod.set_diagnostics(target, ast, nil, errs)
      local msgs = schema_mod.format_errors(errs)
      vim.notify("super-json: Schema validation failed (" .. #errs .. " error(s)): " .. table.concat(msgs, "; "), vim.log.levels.WARN)
      return false, msgs
    end
    schema_mod.clear_diagnostics(target)
    vim.notify("super-json: ✓ Valid JSON & matches schema (" .. vim.fn.fnamemodify(resolved_schema, ":t") .. ").", vim.log.levels.INFO)
    return true, {}
  end

  schema_mod.clear_diagnostics(target)
  local st = parser.stats(ast)
  vim.notify(string.format("super-json: ✓ Valid JSON (%d nodes, depth %d).", st.nodes, st.max_depth), vim.log.levels.INFO)
  return true, {}
end

---Prompt for a schema file path and validate the current JSON buffer against it.
function M.validate_schema_prompt(bufnr)
  vim.ui.input({ prompt = "JSON Schema file path: ", completion = "file" }, function(path)
    if path and vim.trim(path) ~= "" then
      M.validate(vim.trim(path), bufnr)
    end
  end)
end

---Return the JSONPath and jq path at the current cursor position.
function M.cursor_path(bufnr)
  local src, target = get_buf_text(bufnr)
  local ast, err = parser.parse(src)
  if err then
    return nil, nil, err
  end
  local cur = vim.api.nvim_win_get_cursor(0)
  local segs, node = jsonpath.path_at_position(ast, cur[1], cur[2] + 1)
  return jsonpath.format_jsonpath(segs), jsonpath.format_jq_path(segs), nil, node
end

function M.yank_path(use_jq)
  local jp, jqp, err = M.cursor_path()
  if err then
    vim.notify(string.format("super-json: Parse error at L%d:%d: %s", err.line, err.col, err.message), vim.log.levels.ERROR)
    return nil
  end
  local val = use_jq and jqp or jp
  vim.fn.setreg("+", val)
  vim.fn.setreg('"', val)
  vim.notify((use_jq and "Copied jq path: " or "Copied JSONPath: ") .. val, vim.log.levels.INFO)
  return val
end

function M.tree()
  return tree_ui.toggle()
end

function M.jq(initial_query)
  return jq_ui.open(vim.api.nvim_get_current_buf(), initial_query)
end

function M.md_convert(bufnr)
  return md_ui.open(bufnr or vim.api.nvim_get_current_buf(), { live = false })
end

function M.md_live(bufnr)
  return md_ui.toggle_live(bufnr or vim.api.nvim_get_current_buf())
end

function M.diff_disk(bufnr)
  return diff_core.diff_with_disk(bufnr)
end

function M.diff_clipboard(bufnr)
  return diff_core.diff_with_clipboard(bufnr)
end

function M.breadcrumb_toggle()
  return breadcrumb_ui.toggle()
end

function M.toggle_rainbow(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if table_ui.get_active_state(bufnr) then
    return table_ui.toggle_rainbow_columns(bufnr)
  end
  return editor_hl.toggle_rainbow(bufnr)
end

function M.toggle_zebra_rows(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if table_ui.get_active_state(bufnr) then
    return table_ui.toggle_zebra_rows(bufnr)
  end
  return editor_hl.toggle_zebra_rows(bufnr)
end

function M.help(topic)
  return help_ui.open(topic or "global")
end

local function try_datatables()
  if config.options.analytics and config.options.analytics.prefer_datatables == false then
    return nil
  end
  local ok, dt = pcall(require, "super_datatables")
  if ok and type(dt) == "table" and type(dt.open) == "function" then
    if not dt._initialized then
      dt.setup()
    end
    return dt
  end
  return nil
end

---Open current JSON/JSONL buffer (or optional file/root) in CSV-style DuckDB 2D Table View.
function M.table(target)
  local dt = try_datatables()
  if dt then
    return dt.open(target)
  end
  if target and vim.trim(target) ~= "" then
    local t = vim.trim(target)
    if vim.fn.filereadable(vim.fn.expand(t)) == 1 or vim.fn.isdirectory(vim.fn.expand(t)) == 1 or t:find("[%*%?%[]") then
      return table_ui.open_path_or_glob(t)
    end
    return table_ui.open_buffer(vim.api.nvim_get_current_buf(), t)
  end
  return table_ui.open_buffer(vim.api.nvim_get_current_buf())
end

---Load an entire directory (recursive JSON/JSONL/.gz) or glob pattern into DuckDB Table View.
function M.dir(target, pattern)
  local dt = try_datatables()
  if dt then
    return dt.dir(target, pattern)
  end
  if target and vim.trim(target) ~= "" then
    return table_ui.open_path_or_glob(vim.trim(target), pattern)
  end
  local default_dir = vim.fn.getcwd()
  vim.ui.input({ prompt = "Directory or glob for DuckDB JSON analytics: ", default = default_dir, completion = "dir" }, function(input)
    if input and vim.trim(input) ~= "" then
      table_ui.open_path_or_glob(vim.trim(input), pattern)
    end
  end)
  return true
end

---Run DuckDB SUMMARIZE statistical profile on current buffer or active table view.
function M.profile(bufnr)
  return table_ui.profile_current(bufnr)
end

---Open Live DuckDB SQL Analytics Playground.
function M.sql(initial_query)
  local active = table_ui.get_active_state()
  if active then
    local names = {}
    for _, c in ipairs(active.columns) do
      names[#names + 1] = c.name
    end
    sql_ui.open_with_session(active.session, {
      initial_sql = initial_query,
      col_hint = table.concat(names, ", "),
    })
    return true
  end
  return sql_ui.open_for_buffer(vim.api.nvim_get_current_buf(), initial_query)
end

---Export current JSON buffer or active DuckDB table via COPY TO (csv/parquet/json).
function M.export(format, out_path)
  if not duckdb_engine.ensure_available() then
    return false
  end
  local active = table_ui.get_active_state()
  local fmt = (format and format ~= "") and format:lower() or "csv"

  local function do_export(session, state, cleanup)
    local function run(path)
      local p = vim.fn.expand(vim.trim(path))
      duckdb_views.export(session, fmt, p, state, function(ok, err)
        if cleanup then
          session:close()
        end
        if not ok then
          vim.notify("super-json: Export failed: " .. tostring(err), vim.log.levels.ERROR)
        else
          vim.notify("super-json: Exported (" .. fmt:upper() .. ") to " .. p, vim.log.levels.INFO)
        end
      end)
    end
    if out_path and vim.trim(out_path) ~= "" then
      run(out_path)
    else
      vim.ui.input({ prompt = "Export " .. fmt:upper() .. " path: ", default = vim.fn.expand("%:r") .. "." .. fmt, completion = "file" }, function(input)
        if input and vim.trim(input) ~= "" then
          run(input)
        elseif cleanup then
          session:close()
        end
      end)
    end
  end

  if active then
    do_export(active.session, active, false)
    return true
  end

  local session, err = duckdb_engine.new_session()
  if not session then
    vim.notify("super-json: " .. tostring(err), vim.log.levels.ERROR)
    return false
  end
  duckdb_sources.load_buffer(session, vim.api.nvim_get_current_buf(), function(meta, lerr)
    if lerr then
      session:close()
      vim.notify("super-json: " .. lerr, vim.log.levels.ERROR)
      return
    end
    duckdb_views.build_active_views(session, {
      root_array = meta.info.default_root,
      has_filename = meta.info.has_filename,
      flatten_depth = (config.options.analytics and config.options.analytics.flatten_depth) or 2,
    }, function(vinfo, verr)
      if verr then
        session:close()
        vim.notify("super-json: " .. verr, vim.log.levels.ERROR)
        return
      end
      do_export(session, { filters = {}, grep = nil, columns = vinfo.columns }, true)
    end)
  end)
  return true
end

function M.inspect(bufnr)
  return inspector_ui.open(bufnr or vim.api.nvim_get_current_buf(), {
    tree = function() M.tree() end,
    jq = function() M.jq() end,
    format = function() M.format() end,
    minify = function() M.minify() end,
    sort_keys = function() M.sort_keys() end,
    validate = function() M.validate() end,
    yank_path = function() M.yank_path(false) end,
    diff_disk = function() M.diff_disk() end,
    md_live = function() M.md_live() end,
  })
end

function M.hub()
  local items = {
    { label = "󰓫  CSV-Style 2D Table View (DuckDB)", fn = function() M.table() end },
    { label = "󰉋  Folder / Glob JSON Analytics (DuckDB)", fn = function() M.dir() end },
    { label = "󰆼  Live DuckDB SQL Analytics Playground", fn = function() M.sql() end },
    { label = "📊 Dataset Profile (DuckDB SUMMARIZE)", fn = function() M.profile() end },
    { label = "󰈇  Export via DuckDB (CSV / Parquet / JSON)", fn = function() M.export("csv") end },
    { label = "󰙅  Tree Explorer (Toggle)", fn = function() M.tree() end },
    { label = "󰍉  Live jq Query Playground", fn = function() M.jq() end },
    { label = "󰽛  Markdown → JSON (Convert Side-by-Side)", fn = function() M.md_convert() end },
    { label = "󰑓  Markdown → JSON (Live Auto-Sync Preview)", fn = function() M.md_live() end },
    { label = "󰉼  Format / Prettify JSON", fn = function() M.format() end },
    { label = "󰡌  Minify JSON", fn = function() M.minify() end },
    { label = "󰒺  Sort Keys Recursively", fn = function() M.sort_keys() end },
    { label = "󰄬  Validate JSON Syntax / $schema", fn = function() M.validate() end },
    { label = "󰗀  Validate Against Schema File...", fn = function() M.validate_schema_prompt() end },
    { label = "󰆏  Yank JSONPath Under Cursor", fn = function() M.yank_path(false) end },
    { label = "󰆏  Yank jq Path Under Cursor", fn = function() M.yank_path(true) end },
    { label = "󰦓  Semantic Diff vs Disk", fn = function() M.diff_disk() end },
    { label = "󰦓  Semantic Diff vs Clipboard", fn = function() M.diff_clipboard() end },
    { label = "󰈙  Inspector HUD & Stats", fn = function() M.inspect() end },
    { label = "󰌑  Escape JSON String", fn = function() M.escape() end },
    { label = "󰌒  Unescape JSON String", fn = function() M.unescape() end },
    { label = "󰘦  Toggle JSONPath Breadcrumb", fn = function() M.breadcrumb_toggle() end },
    { label = "🌈 Toggle Rainbow Colors (Table / JSON Editor)", fn = function() M.toggle_rainbow() end },
    { label = "▤  Toggle Alternating Row Shading (Table / JSON Editor)", fn = function() M.toggle_zebra_rows() end },
    { label = "❓ Help & Examples Cheatsheet (?)", fn = function() M.help("global") end },
  }

  vim.ui.select(items, {
    prompt = "SuperJson Actions",
    format_item = function(item)
      return item.label
    end,
  }, function(choice)
    if choice and choice.fn then
      choice.fn()
    end
  end)
end

function M.reload()
  for name in pairs(package.loaded) do
    if name:match("^super_json") then
      package.loaded[name] = nil
    end
  end
  vim.g.loaded_super_json = nil
  pcall(vim.cmd, "runtime plugin/super_json.lua")
  local fresh = require("super_json")
  fresh.setup(config.options)
  vim.notify("super-json: Hot-reloaded plugin modules & commands.", vim.log.levels.INFO)
  return fresh
end

local function register_keymaps()
  if config.options.keymaps.enabled == false then
    return
  end
  local p = config.options.keymaps.prefix or "<leader>j"
  local maps = {
    { p .. "h", function() M.hub() end, "JSON: SuperJson Action Hub" },
    { p .. "t", function() M.tree() end, "JSON: Toggle Tree Explorer" },
    { p .. "T", function() M.table() end, "JSON: CSV-Style 2D Table View (DuckDB)" },
    { p .. "G", function() M.dir() end, "JSON: Folder / Glob Analytics (DuckDB)" },
    { p .. "a", function() M.profile() end, "JSON: Dataset Profile (DuckDB SUMMARIZE)" },
    { p .. "S", function() M.sql() end, "JSON: Live DuckDB SQL Playground" },
    { p .. "X", function() M.export("csv") end, "JSON: Export CSV / Parquet / JSON (DuckDB)" },
    { p .. "q", function() M.jq() end, "JSON: Live jq Query Playground" },
    { p .. "m", function() M.md_convert() end, "JSON: Convert Markdown to JSON" },
    { p .. "M", function() M.md_live() end, "JSON: Live Markdown → JSON Preview" },
    { p .. "f", function() M.format() end, "JSON: Format / Prettify" },
    { p .. "F", function() M.minify() end, "JSON: Minify" },
    { p .. "s", function() M.sort_keys() end, "JSON: Sort Keys Recursively" },
    { p .. "v", function() M.validate() end, "JSON: Validate Syntax / Schema" },
    { p .. "V", function() M.validate_schema_prompt() end, "JSON: Validate Against Schema File" },
    { p .. "y", function() M.yank_path(false) end, "JSON: Yank JSONPath Under Cursor" },
    { p .. "Y", function() M.yank_path(true) end, "JSON: Yank jq Path Under Cursor" },
    { p .. "d", function() M.diff_disk() end, "JSON: Semantic Diff vs Disk" },
    { p .. "D", function() M.diff_clipboard() end, "JSON: Semantic Diff vs Clipboard" },
    { p .. "e", function() M.escape() end, "JSON: Escape String" },
    { p .. "E", function() M.unescape() end, "JSON: Unescape String" },
    { p .. "i", function() M.inspect() end, "JSON: Inspector HUD" },
    { p .. "b", function() M.breadcrumb_toggle() end, "JSON: Toggle JSONPath Breadcrumb" },
    { p .. "r", function() M.toggle_rainbow() end, "JSON: Toggle Rainbow Colors (Table / Editor)" },
    { p .. "z", function() M.toggle_zebra_rows() end, "JSON: Toggle Alternating Row Shading (Table / Editor)" },
    { p .. "?", function() M.help("global") end, "JSON: Help & Examples Cheatsheet" },
  }
  for _, m in ipairs(maps) do
    vim.keymap.set("n", m[1], m[2], { silent = true, desc = m[3] })
  end
end

function M.setup(opts)
  config.setup(opts)
  breadcrumb_ui.attach()
  editor_hl.attach()
  register_keymaps()
  M._initialized = true
  return M
end

-- Expose core modules for programmatic use & testing
M.parser = parser
M.formatter = formatter
M.jsonpath = jsonpath
M.schema = schema_mod
M.md_to_json = md_to_json
M.jq_core = jq_core
M.duckdb_engine = duckdb_engine
M.duckdb_sources = duckdb_sources
M.duckdb_views = duckdb_views
M.editor_hl = editor_hl

return M

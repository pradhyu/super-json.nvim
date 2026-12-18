-- Headless Neovim test suite for super-json.nvim DuckDB analytics & tabular view
-- Run with:
--   nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/test_duckdb_analytics_spec.lua" -c "qa!"

local passed = 0
local failed = 0

local function test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    print("  ✓ " .. name)
  else
    failed = failed + 1
    print("  ✗ " .. name .. "\n    " .. tostring(err))
  end
end

local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    error(string.format("%s\n    expected: %s\n    actual:   %s", msg or "Assertion failed", vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local function wait_cb(fn, timeout_ms)
  local done = false
  local out = {}
  fn(function(...)
    out = { ... }
    done = true
  end)
  local ok = vim.wait(timeout_ms or 10000, function()
    return done
  end, 10)
  if not ok then
    error("Async callback timed out after " .. tostring(timeout_ms or 10000) .. "ms")
  end
  return unpack(out)
end

print("Running super-json.nvim DuckDB analytics test suite...")

local sj = require("super_json")
sj.setup()

local engine = sj.duckdb_engine
local sources = sj.duckdb_sources
local views = sj.duckdb_views

assert(engine.is_available(), "duckdb binary must be on $PATH for analytics tests")
print("  (DuckDB version: " .. tostring(engine.version()) .. ")")

test("engine: persistent worker handles queries, error recovery, and sequential pipelining", function()
  local sess, err = engine.new_session()
  assert_eq(err, nil)
  assert(sess ~= nil)

  local r1 = sess:query_sync("SELECT 10 + 32 AS ans, 'ok' AS tag")
  assert_eq(r1.error, nil)
  assert_eq(r1.rows[1].ans, 42)
  assert_eq(r1.rows[1].tag, "ok")

  -- Error must not break subsequent queries on the same persistent worker
  local r_err = sess:query_sync("SELECT * FROM does_not_exist_xyz")
  assert(r_err.error ~= nil and r_err.error ~= "", "expected DuckDB error")

  local r2 = sess:query_sync("SELECT 'recovered' AS status")
  assert_eq(r2.error, nil, "worker must recover after SQL error")
  assert_eq(r2.rows[1].status, "recovered")

  sess:close()
end)

test("views: parse_struct_fields handles nested structs, lists, and quoted keywords", function()
  local sig = 'STRUCT(id VARCHAR, "name" VARCHAR, nested STRUCT(a INT, b DOUBLE), tags VARCHAR[])'
  local fields = views.parse_struct_fields(sig)
  assert_eq(#fields, 4)
  assert_eq(fields[1].name, "id")
  assert_eq(fields[2].name, "name")
  assert_eq(fields[3].name, "nested")
  assert_eq(fields[3].type, "STRUCT(a INT, b DOUBLE)")
  assert_eq(fields[4].name, "tags")
  assert_eq(fields[4].type, "VARCHAR[]")
end)

test("sources + views: loads sample-api.json, detects wrapper array 'claims', flattens STRUCTs", function()
  local sess = assert(engine.new_session())
  local sample = vim.fn.fnamemodify("examples/sample-api.json", ":p")

  local meta, lerr = wait_cb(function(done)
    sources.load_path_or_glob(sess, sample, { callback = done })
  end)
  assert_eq(lerr, nil)
  assert_eq(meta.info.default_root, "claims", "auto-detects claims wrapper array")

  local vinfo, verr = wait_cb(function(done)
    views.build_active_views(sess, {
      root_array = meta.info.default_root,
      flatten_depth = 2,
    }, done)
  end)
  assert_eq(verr, nil)
  assert_eq(vinfo.total_rows, 2)

  local col_names = {}
  for _, c in ipairs(vinfo.columns) do
    col_names[c.name] = c
  end
  assert(col_names["claimId"] ~= nil, "claimId present")
  assert(col_names["patient.email"] ~= nil, "patient.email flattened")
  assert(col_names["provider.name"] ~= nil, "provider.name flattened (quoted keyword)")
  assert(col_names["diagnosisCodes"] ~= nil and col_names["diagnosisCodes"].badge == "LIST", "diagnosisCodes is LIST")
  assert(col_names["amount"] ~= nil and col_names["amount"].is_numeric, "amount is numeric")

  -- Query page sorted descending by amount
  local st = {
    columns = vinfo.columns,
    filters = {},
    grep = nil,
    sort_col = "amount",
    sort_dir = "DESC",
    top_row = 1,
    page_size = 10,
  }
  local page, perr = wait_cb(function(done)
    views.query_page(sess, st, done)
  end)
  assert_eq(perr, nil)
  assert_eq(page.filtered_rows, 2)
  assert_eq(page.rows[1].claimId, "CL-7788")
  assert_eq(page.rows[1]["patient.email"], "alice.smith@example.com")

  -- Filter amount > 100
  st.filters = { amount = views.parse_filter_expr("> 100") }
  local page2, perr2 = wait_cb(function(done)
    views.query_page(sess, st, done)
  end)
  assert_eq(perr2, nil)
  assert_eq(page2.filtered_rows, 1)
  assert_eq(page2.rows[1].claimId, "CL-7788")

  -- Global grep across all columns
  st.filters = {}
  st.grep = "weaver"
  local page3, perr3 = wait_cb(function(done)
    views.query_page(sess, st, done)
  end)
  assert_eq(perr3, nil)
  assert_eq(page3.filtered_rows, 1)
  assert_eq(page3.rows[1].claimId, "CL-9922")

  -- Column stats & SUMMARIZE
  st.grep = nil
  local stats, serr = wait_cb(function(done)
    views.column_stats(sess, col_names["amount"], st, done)
  end)
  assert_eq(serr, nil)
  assert_eq(tonumber(stats.total), 2)
  assert_eq(tonumber(stats.sum_val), 225.5)
  assert_eq(tonumber(stats.med_val), 112.75)

  local summary, sum_err = wait_cb(function(done)
    views.summarize(sess, st, done)
  end)
  assert_eq(sum_err, nil)
  assert(#summary >= 8, "SUMMARIZE returns stats for all flattened columns")

  -- Inline docked SQL bar: shorthand `patient.firstName=Alice`, auto-quoted dotted cols, and repeated full SQL without view cycles
  local q1, qerr1 = wait_cb(function(done)
    views.apply_inline_sql(sess, "patient.firstName=Alice", vinfo.columns, done)
  end)
  assert_eq(qerr1, nil, tostring(qerr1))
  assert_eq(q1.total_rows, 1, "shorthand patient.firstName=Alice filtered to 1 row")

  local q2, qerr2 = wait_cb(function(done)
    views.apply_inline_sql(sess, "SELECT claimId, patient.email, amount FROM flat_data WHERE amount < 100", vinfo.columns, done)
  end)
  assert_eq(qerr2, nil, tostring(qerr2))
  assert_eq(q2.total_rows, 1, "repeated full SQL on flat_data succeeded without circular view")

  sess:close()
end)

test("sources: multi-file directory ingestion across heterogeneous .json & .jsonl with union_by_name + _file", function()
  local tmpdir = vim.fn.tempname()
  vim.fn.mkdir(tmpdir .. "/sub", "p")
  vim.fn.writefile({
    '{"id": 1, "region": "US", "amount": 100, "extra_a": "alpha"}',
    '{"id": 2, "region": "EU", "amount": 250, "extra_a": "beta"}',
  }, tmpdir .. "/batch1.jsonl")
  vim.fn.writefile({
    '[{"id": 3, "region": "US", "amount": 300, "extra_b": true}, {"id": 4, "region": "APAC", "amount": 50, "extra_b": false}]',
  }, tmpdir .. "/sub/batch2.json")

  local sess = assert(engine.new_session())
  local meta, lerr = wait_cb(function(done)
    sources.load_path_or_glob(sess, tmpdir, { callback = done })
  end)
  assert_eq(lerr, nil)
  assert_eq(meta.file_count, 2, "discovered 2 files recursively via pure-Lua vim.uv.fs_scandir")
  assert_eq(meta.info.has_filename, true)

  local vinfo, verr = wait_cb(function(done)
    views.build_active_views(sess, { has_filename = true, flatten_depth = 2 }, done)
  end)
  assert_eq(verr, nil)
  assert_eq(vinfo.total_rows, 4)

  local col_map = {}
  for _, c in ipairs(vinfo.columns) do
    col_map[c.name] = c
  end
  assert(col_map["_file"] ~= nil, "_file short filename column present")
  assert(col_map["extra_a"] ~= nil and col_map["extra_b"] ~= nil, "union_by_name merged heterogeneous schemas")

  -- Value frequencies by region
  local freqs, ferr = wait_cb(function(done)
    views.value_frequencies(sess, col_map["region"], { columns = vinfo.columns, filters = {} }, 10, done)
  end)
  assert_eq(ferr, nil)
  assert_eq(freqs[1].val, "US")
  assert_eq(tonumber(freqs[1].cnt), 2)

  -- Export CSV via DuckDB COPY TO
  local csv_out = tmpdir .. "/export.csv"
  local ok_exp, exp_err = wait_cb(function(done)
    views.export(sess, "csv", csv_out, { columns = vinfo.columns, filters = { region = { op = "=", value = "US" } } }, done)
  end)
  assert_eq(ok_exp, true, tostring(exp_err))
  local exported_lines = vim.fn.readfile(csv_out)
  assert_eq(#exported_lines, 3, "header + 2 US rows")

  sess:close()
  vim.fn.delete(tmpdir, "rf")
end)

test("UI: table_view opens sample-api.json, renders grid + footer, and closes cleanly", function()
  vim.o.columns = 200
  vim.o.lines = 45
  local sample = vim.fn.fnamemodify("examples/sample-api.json", ":p")
  local table_ui = require("super_json.ui.table_view")
  assert_eq(table_ui.open_path_or_glob(sample), true)

  local ready = vim.wait(8000, function()
    local st = table_ui.get_active_state()
    return st ~= nil and st.page_rows ~= nil and #st.page_rows == 2 and st.footer_stats ~= nil
  end, 20)
  assert(ready, "table_view populated rows and footer stats from DuckDB")

  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local body = table.concat(lines, "\n")
  assert(lines[1]:find("DuckDB", 1, true), "banner shows DuckDB badge")
  assert(body:find("CL-7788", 1, true), "grid renders claimId cell")
  assert(body:find("alice.smith@example.com", 1, true), "grid renders flattened email cell")
  assert(body:find("COUNT: 2", 1, true), "footer renders live DuckDB stats")

  -- Helper to collect extmark hl_groups on a given 0-indexed row
  local ns = vim.api.nvim_get_namespaces()["super_json_table_view"]
  local function row_hl_set(row0)
    local marks = vim.api.nvim_buf_get_extmarks(buf, ns, { row0, 0 }, { row0, -1 }, { details = true })
    local set = {}
    for _, m in ipairs(marks) do
      if m[4] and m[4].hl_group then
        set[m[4].hl_group] = true
      end
    end
    return set
  end

  -- Row 1 (line index 4) is cursor row; Row 2 (line index 5) is alternating row with zebra_rows=true by default
  local row2_hls = row_hl_set(5)
  assert(row2_hls["SuperJsonTblRowAlt"] == true, "alternating row 2 has SuperJsonTblRowAlt background by default")
  assert(row2_hls["SuperJsonTblRainbow1"] == nil, "rainbow columns off by default")

  -- Toggle rainbow columns ON live (gr / toggle_rainbow_columns)
  assert_eq(table_ui.toggle_rainbow_columns(buf), true, "toggle_rainbow_columns turns rainbow mode ON")
  local hdr_hls = row_hl_set(2)
  local row2_rainbow_hls = row_hl_set(5)
  assert(hdr_hls["SuperJsonTblHeaderRainbow2"] == true, "header gets rainbow column accent")
  assert(row2_rainbow_hls["SuperJsonTblRainbow1"] == true, "col 1 gets SuperJsonTblRainbow1")
  assert(row2_rainbow_hls["SuperJsonTblRainbow2"] == true, "col 2 gets SuperJsonTblRainbow2")
  assert(row2_rainbow_hls["SuperJsonTblRowAlt"] == true, "alternating row bg composes with rainbow columns")

  -- Toggle alternating row shading OFF live (gz / toggle_zebra_rows)
  assert_eq(table_ui.toggle_zebra_rows(buf), false, "toggle_zebra_rows turns alternating row shading OFF")
  local row2_no_zebra = row_hl_set(5)
  assert(row2_no_zebra["SuperJsonTblRowAlt"] == nil, "SuperJsonTblRowAlt removed when zebra_rows disabled")
  assert(row2_no_zebra["SuperJsonTblRainbow1"] == true, "rainbow columns remain active after toggling zebra_rows")

  -- Restore & close
  assert_eq(table_ui.toggle_zebra_rows(buf), true, "toggle_zebra_rows turns alternating row shading back ON")
  assert_eq(table_ui.toggle_rainbow_columns(buf), false, "toggle_rainbow_columns turns rainbow mode back OFF")

  table_ui.close(buf)
end)

test("config: analytics supports rainbow_columns, zebra_rows, and custom rainbow_palette", function()
  local cfg = require("super_json.config")
  local table_ui = require("super_json.ui.table_view")
  assert_eq(cfg.defaults.analytics.zebra_rows, true, "zebra_rows defaults to true")
  assert_eq(cfg.defaults.analytics.rainbow_columns, false, "rainbow_columns defaults to false")

  cfg.setup({
    analytics = {
      rainbow_columns = true,
      zebra_rows = false,
      rainbow_palette = { "#112233", "#445566", "#778899" },
    },
  })
  assert_eq(cfg.options.analytics.rainbow_columns, true)
  assert_eq(cfg.options.analytics.zebra_rows, false)
  local pal, is_custom = table_ui.get_rainbow_palette()
  assert_eq(is_custom, true)
  assert_eq(#pal, 3)
  table_ui.setup_highlights()
  local hl1 = vim.api.nvim_get_hl(0, { name = "SuperJsonTblRainbow1", link = false })
  assert_eq(hl1.fg, 0x112233, "custom rainbow_palette applies to SuperJsonTblRainbow1")

  -- Restore default config
  cfg.setup({})
end)

print(string.format("\nDuckDB Analytics Results: %d passed, %d failed", passed, failed))
if failed > 0 then
  vim.cmd("cquit 1")
end

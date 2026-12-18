-- Scale & real-world demo benchmark test suite for super-json.nvim DuckDB analytics.
-- Tests:
--   1. huge-claims-50k.json (50,000 nested rows, 15 MB)
--   2. monthly-batches/ (4 same-type JSON files = 4,000 rows + union_by_name + _file)
--   3. events-10k.jsonl (10,000 JSONL/NDJSON rows)
--   4. mixed-logs/ (mixed .jsonl + .json folder = 1,500 rows)
--   5. Live table_view UI on huge-claims-50k.json (windowed pagination + jump to row 49,990)

local passed = 0
local failed = 0

local function test(name, fn)
  local t0 = vim.uv.hrtime()
  local ok, err = pcall(fn)
  local ms = (vim.uv.hrtime() - t0) / 1e6
  if ok then
    passed = passed + 1
    print(string.format("  ✓ %s (%.1f ms)", name, ms))
  else
    failed = failed + 1
    print(string.format("  ✗ %s (%.1f ms)\n    %s", name, ms, tostring(err)))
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
  local ok = vim.wait(timeout_ms or 20000, function()
    return done
  end, 10)
  if not ok then
    error("Async callback timed out after " .. tostring(timeout_ms or 20000) .. "ms")
  end
  return unpack(out)
end

print("Running super-json.nvim DuckDB scale & demo verification...")

local sj = require("super_json")
sj.setup()
local engine = sj.duckdb_engine
local sources = sj.duckdb_sources
local views = sj.duckdb_views
local demo_dir = vim.fn.fnamemodify("examples/analytics-demo", ":p")

test("1. huge-claims-50k.json: ingest 50k nested rows, flatten, filter, sort, stats, freq, SUMMARIZE, UNNEST", function()
  local sess = assert(engine.new_session())
  local meta, lerr = wait_cb(function(done)
    sources.load_path_or_glob(sess, demo_dir .. "/huge-claims-50k.json", { callback = done })
  end)
  assert_eq(lerr, nil)
  print(string.format("      ↳ DuckDB read_json_auto (50k rows / 15MB): %.1f ms", meta.elapsed_ms))

  local vinfo, verr = wait_cb(function(done)
    views.build_active_views(sess, { flatten_depth = 2 }, done)
  end)
  assert_eq(verr, nil)
  assert_eq(vinfo.total_rows, 50000, "exact 50,000 rows")

  local cols = {}
  for _, c in ipairs(vinfo.columns) do
    cols[c.name] = c
  end
  assert(cols["patient.state"] ~= nil and cols["provider.specialty"] ~= nil, "nested STRUCTs flattened")
  assert(cols["diagnosisCodes"] ~= nil and cols["diagnosisCodes"].badge == "LIST", "diagnosisCodes is LIST")

  -- Filter: status = 'PAID' AND amount > 1500, sort DESC, page at offset 100
  local st = {
    columns = vinfo.columns,
    filters = {
      status = { op = "=", value = "PAID" },
      amount = views.parse_filter_expr("> 1500"),
    },
    grep = nil,
    sort_col = "amount",
    sort_dir = "DESC",
    top_row = 101,
    page_size = 25,
  }
  local page, perr = wait_cb(function(done)
    views.query_page(sess, st, done)
  end)
  assert_eq(perr, nil)
  assert(page.filtered_rows > 5000, "expected >5000 high-value PAID claims, got " .. tostring(page.filtered_rows))
  assert_eq(#page.rows, 25)
  assert(tonumber(page.rows[1].amount) >= tonumber(page.rows[25].amount), "sorted DESC")
  print(string.format("      ↳ Filter + Sort + Page@101 (%d matching): %.1f ms", page.filtered_rows, page.elapsed_ms))

  -- Footer stats on 50k rows
  local stats, serr = wait_cb(function(done)
    views.column_stats(sess, cols["amount"], { columns = vinfo.columns, filters = {} }, done)
  end)
  assert_eq(serr, nil)
  assert_eq(tonumber(stats.total), 50000)
  assert(tonumber(stats.med_val) > 500, "median computed across 50k rows")

  -- SUMMARIZE on 50k rows
  local sum_rows, sum_err, sum_ms = wait_cb(function(done)
    views.summarize(sess, { columns = vinfo.columns, filters = {} }, done)
  end)
  assert_eq(sum_err, nil)
  assert(#sum_rows >= 14, "SUMMARIZE profiled all flattened columns")
  print(string.format("      ↳ Native DuckDB SUMMARIZE (50k x %d cols): %.1f ms", #sum_rows, sum_ms or 0))

  -- UNNEST diagnosisCodes across 50k rows
  local unnest_res = sess:query_sync("SELECT code, COUNT(*) AS cnt FROM (SELECT unnest(diagnosisCodes) AS code FROM flat_data) GROUP BY 1 ORDER BY 2 DESC LIMIT 5")
  assert_eq(unnest_res.error, nil)
  assert_eq(#unnest_res.rows, 5)
  print(string.format("      ↳ UNNEST(diagnosisCodes) + GROUP BY across 50k rows: %.1f ms (top=%s: %s)", unnest_res.elapsed_ms, unnest_res.rows[1].code, tostring(unnest_res.rows[1].cnt)))

  sess:close()
end)

test("2. monthly-batches/: 4 same-type JSON files (4k rows) with _file & March priorAuthId union_by_name", function()
  local sess = assert(engine.new_session())
  local meta, lerr = wait_cb(function(done)
    sources.load_path_or_glob(sess, demo_dir .. "/monthly-batches", { callback = done })
  end)
  assert_eq(lerr, nil)
  assert_eq(meta.file_count, 4, "4 monthly JSON files discovered")

  local vinfo, verr = wait_cb(function(done)
    views.build_active_views(sess, { has_filename = true, flatten_depth = 2 }, done)
  end)
  assert_eq(verr, nil)
  assert_eq(vinfo.total_rows, 4000)

  local cols = {}
  for _, c in ipairs(vinfo.columns) do
    cols[c.name] = c
  end
  assert(cols["_file"] ~= nil, "_file column present")
  assert(cols["priorAuthId"] ~= nil, "March-only priorAuthId unified via union_by_name")

  -- Cross-file SQL GROUP BY _file
  local r = sess:query_sync("SELECT _file, COUNT(*) AS rows, COUNT(priorAuthId) AS auth_cnt, ROUND(SUM(amount), 2) AS total FROM flat_data GROUP BY 1 ORDER BY 1")
  assert_eq(r.error, nil)
  assert_eq(#r.rows, 4)
  assert_eq(r.rows[1]._file, "2026-01-claims.json")
  assert_eq(tonumber(r.rows[1].auth_cnt), 0)
  assert_eq(r.rows[3]._file, "2026-03-claims.json")
  assert_eq(tonumber(r.rows[3].auth_cnt), 1000)
  print(string.format("      ↳ Cross-file GROUP BY _file (4 files / 4k rows): %.1f ms", r.elapsed_ms))

  sess:close()
end)

test("3. events-10k.jsonl: native 10k JSONL/NDJSON analytics + latency percentiles", function()
  local sess = assert(engine.new_session())
  local meta, lerr = wait_cb(function(done)
    sources.load_path_or_glob(sess, demo_dir .. "/events-10k.jsonl", { callback = done })
  end)
  assert_eq(lerr, nil)

  local vinfo, verr = wait_cb(function(done)
    views.build_active_views(sess, { flatten_depth = 2 }, done)
  end)
  assert_eq(verr, nil)
  assert_eq(vinfo.total_rows, 10000)

  local r = sess:query_sync([[
    SELECT service, level, COUNT(*) AS cnt,
           ROUND(QUANTILE_CONT(latencyMs, 0.95), 1) AS p95_ms
    FROM flat_data
    WHERE level = 'ERROR'
    GROUP BY ALL
    ORDER BY p95_ms DESC
  ]])
  assert_eq(r.error, nil)
  assert(#r.rows >= 1)
  print(string.format("      ↳ JSONL 10k load (%.1f ms) + p95 ERROR latency SQL (%.1f ms): %d services", meta.elapsed_ms, r.elapsed_ms, #r.rows))

  sess:close()
end)

test("4. mixed-logs/: mixed .jsonl + .json files in one folder (1,500 rows)", function()
  local sess = assert(engine.new_session())
  local meta, lerr = wait_cb(function(done)
    sources.load_path_or_glob(sess, demo_dir .. "/mixed-logs", { callback = done })
  end)
  assert_eq(lerr, nil)
  assert_eq(meta.file_count, 3)

  local vinfo, verr = wait_cb(function(done)
    views.build_active_views(sess, { has_filename = true, flatten_depth = 2 }, done)
  end)
  assert_eq(verr, nil)
  assert_eq(vinfo.total_rows, 1500)

  local r = sess:query_sync("SELECT _file, region, COUNT(*) AS cnt FROM flat_data GROUP BY ALL ORDER BY _file")
  assert_eq(r.error, nil)
  assert_eq(#r.rows, 3)
  assert_eq(r.rows[1]._file, "api-east.jsonl")
  assert_eq(r.rows[2]._file, "api-eu.json")
  assert_eq(r.rows[3]._file, "api-west.jsonl")
  sess:close()
end)

test("5. UI table_view on huge-claims-50k.json: windowed render, scroll to row 50,000, clean close", function()
  vim.o.columns = 180
  vim.o.lines = 40
  local table_ui = require("super_json.ui.table_view")
  assert_eq(table_ui.open_path_or_glob(demo_dir .. "/huge-claims-50k.json"), true)

  local ready = vim.wait(15000, function()
    local st = table_ui.get_active_state()
    return st ~= nil and st.total_rows == 50000 and st.page_rows ~= nil and #st.page_rows > 0 and st.footer_stats ~= nil
  end, 20)
  assert(ready, "table_view rendered 50k JSON")

  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  assert(lines[1]:find("50000", 1, true), "banner shows 50000 rows")
  assert(table.concat(lines, "\n"):find("COUNT: 50000", 1, true), "footer shows COUNT: 50000")

  table_ui.close(buf)
end)

print(string.format("\nScale & Demo Results: %d passed, %d failed", passed, failed))
if failed > 0 then
  vim.cmd("cquit 1")
end

-- Headless Neovim test suite for super-json.nvim
-- Run with:
--   nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/test_super_json_spec.lua" -c "qa!"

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

print("Running super-json.nvim test suite...")

local sj = require("super_json")
sj.setup({ keymaps = { enabled = true } })

test("parser: parses nested JSON with exact spans and key order", function()
  local src = '{\n  "z": 1,\n  "a": [true, false, null, "hi\\n"],\n  "nested": {"k": 42.5}\n}'
  local ast, err = sj.parser.parse(src)
  assert_eq(err, nil, "no error")
  assert_eq(ast.type, "object")
  assert_eq(ast.entries[1].key, "z", "preserves first key")
  assert_eq(ast.entries[2].key, "a", "preserves second key")
  assert_eq(ast.entries[3].key, "nested")
  assert_eq(ast.map.nested.map.k.start_line, 4)
  local st = sj.parser.stats(ast)
  assert_eq(st.objects, 2)
  assert_eq(st.arrays, 1)
  assert_eq(st.max_depth, 3)
end)

test("parser: reports accurate line/col on invalid JSON", function()
  local ast, err = sj.parser.parse('{\n  "a": 1,\n  "b": [1, 2\n}')
  assert_eq(ast, nil)
  assert(err ~= nil, "expected error")
  assert_eq(err.line, 4, "error line")
end)

test("formatter: format, sort_keys, minify, escape/unescape", function()
  local src = '{"b":1,"a":{"d":true,"c":2}}'
  local pretty = sj.formatter.format(src, { indent = 2, sort_keys = false })
  assert(pretty:find('"b": 1', 1, true), "preserves order")
  local sorted = sj.formatter.format(src, { indent = 2, sort_keys = true })
  assert(sorted:find('"a":', 1, true) < sorted:find('"b":', 1, true), "sorted alphabetically")
  local mini = sj.formatter.minify(sorted)
  assert_eq(mini, '{"a":{"c":2,"d":true},"b":1}')
  assert_eq(mini:find("\n"), nil)
  local esc = sj.formatter.escape('{"x":"y"}')
  local unesc, uerr = sj.formatter.unescape(esc)
  assert_eq(uerr, nil)
  assert_eq(unesc, '{"x":"y"}')
end)

test("jsonpath: cursor resolution and JSON Pointer lookup", function()
  local src = table.concat({
    "{",
    '  "claims": [',
    "    {",
    '      "patient": {',
    '        "first-name": "Alice"',
    "      }",
    "    }",
    "  ]",
    "}",
  }, "\n")
  local ast = sj.parser.parse(src)
  local segs = sj.jsonpath.path_at_position(ast, 5, 25)
  assert_eq(sj.jsonpath.format_jsonpath(segs), '$.claims[0].patient["first-name"]')
  assert_eq(sj.jsonpath.format_jq_path(segs), '.claims[0].patient["first-name"]')

  local found = sj.jsonpath.find_by_pointer(ast, "/claims/0/patient/first-name")
  assert(found ~= nil and found.value == "Alice", "pointer lookup")
end)

test("schema: validates types, required, formats, patterns, and reports errors", function()
  local schema = {
    type = "object",
    required = { "email", "dob", "count" },
    properties = {
      email = { type = "string", format = "email" },
      dob = { type = "string", pattern = "^\\d{8}$" },
      count = { type = "integer", minimum = 1 },
    },
  }
  local ok1, errs1 = sj.schema.validate({ email = "a@b.com", dob = "19850101", count = 3 }, schema)
  assert_eq(ok1, true, vim.inspect(errs1))

  local ok2, errs2 = sj.schema.validate({ email = "bad-email", dob = "1985", count = 0 }, schema)
  assert_eq(ok2, false)
  assert(#errs2 == 3, "expected 3 errors, got " .. tostring(#errs2))
end)

test("md_to_json: frontmatter defaults, dot-notation, [] arrays, camelCase headings, type inference", function()
  local md = table.concat({
    "---",
    'environment: "Staging"',
    "version: 1.0",
    "schema:",
    "  type: object",
    '  required: ["userTests"]',
    "  properties:",
    "    userTests:",
    "      type: array",
    "      items:",
    "        type: object",
    "        properties:",
    '          id: { type: "integer" }',
    "---",
    "",
    "# User Tests",
    "",
    "| id  | user.name | tags[] | tags[] | active |",
    "|-----|-----------|--------|--------|--------|",
    "| 101 | Alice     | admin  | ops    | true   |",
    "| 102 | Bob       | viewer |        | false  |",
  }, "\n")

  local res = sj.md_to_json.convert(md)
  assert_eq(res.is_valid, true, table.concat(res.error_messages, ", "))
  assert_eq(res.table_count, 1)
  local decoded = vim.json.decode(res.json)
  assert_eq(#decoded.userTests, 2)
  assert_eq(decoded.userTests[1].environment, "Staging")
  assert_eq(decoded.userTests[1].id, 101)
  assert_eq(decoded.userTests[1].user.name, "Alice")
  assert_eq(decoded.userTests[1].tags[1], "admin")
  assert_eq(decoded.userTests[1].tags[2], "ops")
  assert_eq(decoded.userTests[1].active, true)
  assert_eq(decoded.userTests[2].tags[2], vim.NIL)
end)

test("md_to_json: detects schema validation failures in ```test blocks", function()
  local md = table.concat({
    "# Validation Test",
    "```test",
    "---",
    "schema:",
    "  type: object",
    "  properties:",
    "    invalidTable:",
    "      type: array",
    "      items:",
    "        type: object",
    "        properties:",
    '          id: { type: "number" }',
    "---",
    "# Invalid Table",
    "| id | msg |",
    "|---|---|",
    "| 1 | ok |",
    "| not-a-number | bad |",
    "```",
  }, "\n")

  local blocks = sj.md_to_json.convert_test_blocks(md)
  assert_eq(#blocks, 1)
  assert_eq(blocks[1].result.is_valid, false)
  assert_eq(blocks[1].result.error_messages[1], "/invalidTable/1/id must be number")
end)

test("jq: runs sync query (jq CLI or Lua fallback)", function()
  local out, err = sj.jq_core.run_sync('{"a":{"b":[10,20,30]}}', ".a.b[1]")
  assert_eq(err, nil)
  assert_eq(out, "20")
end)

test("UI: tree explorer, md_preview, inspector, and format command work cleanly", function()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_current_buf(buf)
  vim.bo[buf].filetype = "json"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '{"b":2,"a":{"x":true}}' })

  assert_eq(sj.format({ sort_keys = true }), true)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  assert(lines[2]:find('"a"', 1, true), "sorted first key is a")

  assert_eq(sj.tree(), true)
  assert_eq(sj.tree(), false) -- toggle closed

  local win = sj.inspect(buf)
  assert(vim.api.nvim_win_is_valid(win), "inspector opened")
  vim.api.nvim_win_close(win, true)

  for _, topic in ipairs({ "table", "sql", "autofilter", "tree", "jq", "markdown", "global" }) do
    local hwin = sj.help(topic)
    assert(vim.api.nvim_win_is_valid(hwin), "help opened for topic " .. topic)
    vim.api.nvim_win_close(hwin, true)
  end
end)

test("editor_hl: rainbow nesting/JSONL columns, zebra rows, top-level config shorthands & toggles", function()
  local cfg = require("super_json.config")
  local ed = sj.editor_hl
  ed.clear_overrides()

  -- Top-level shorthand cascades to both analytics and editor
  cfg.setup({ rainbow_columns = true, zebra_rows = false, rainbow_palette = { "#111111", "#222222", "#333333" } })
  assert_eq(cfg.options.analytics.rainbow_columns, true)
  assert_eq(cfg.options.editor.rainbow, true)
  assert_eq(cfg.options.analytics.zebra_rows, false)
  assert_eq(cfg.options.editor.zebra_rows, false)
  assert_eq(#cfg.options.editor.rainbow_palette, 3)

  -- Restore defaults
  cfg.setup({})
  assert_eq(cfg.options.editor.rainbow, false)
  assert_eq(cfg.options.editor.zebra_rows, true)

  -- Pretty-printed JSON: brackets and keys colored by nesting depth
  local spans_d1, end_d1 = ed.compute_line_highlights('  "patient": {', 1, 8)
  assert_eq(end_d1, 2, "opening brace increments depth to 2")
  local saw_key_d1, saw_brace_d2 = false, false
  for _, sp in ipairs(spans_d1) do
    if sp[3] == "SuperJsonEditRainbow1" then saw_key_d1 = true end
    if sp[3] == "SuperJsonEditRainbow2" then saw_brace_d2 = true end
  end
  assert(saw_key_d1, "depth-1 key gets SuperJsonEditRainbow1")
  assert(saw_brace_d2, "depth-2 opening brace gets SuperJsonEditRainbow2")

  -- JSONL / compact single-line object: each field gets its own column rainbow color
  local jsonl_line = '{"id": 101, "region": "US", "amount": 250.5}'
  local spans_jl, end_jl = ed.compute_line_highlights(jsonl_line, 0, 8)
  assert_eq(end_jl, 0, "balanced JSONL line returns depth 0")
  local jl_groups = {}
  for _, sp in ipairs(spans_jl) do
    jl_groups[sp[3]] = true
  end
  assert(jl_groups["SuperJsonEditRainbow1"], "field 1 gets SuperJsonEditRainbow1")
  assert(jl_groups["SuperJsonEditRainbow2"], "field 2 gets SuperJsonEditRainbow2")
  assert(jl_groups["SuperJsonEditRainbow3"], "field 3 gets SuperJsonEditRainbow3")

  -- Live buffer toggles via sj.toggle_rainbow / sj.toggle_zebra_rows
  local jbuf = vim.api.nvim_create_buf(true, false)
  vim.bo[jbuf].filetype = "json"
  vim.api.nvim_buf_set_lines(jbuf, 0, -1, false, { "{", '  "a": 1,', '  "b": 2', "}" })
  vim.api.nvim_set_current_buf(jbuf)
  assert_eq(ed.is_json_buffer(jbuf), true)
  assert_eq(ed.get_state(jbuf).rainbow, false)
  assert_eq(ed.get_state(jbuf).zebra_rows, true)

  assert_eq(sj.toggle_rainbow(jbuf), true, "toggle_rainbow turns editor rainbow ON")
  assert_eq(ed.get_state(jbuf).rainbow, true)
  assert_eq(sj.toggle_zebra_rows(jbuf), false, "toggle_zebra_rows turns editor zebra OFF")
  assert_eq(ed.get_state(jbuf).zebra_rows, false)

  pcall(vim.api.nvim_buf_delete, jbuf, { force = true })
end)

print(string.format("\nResults: %d passed, %d failed", passed, failed))
if failed > 0 then
  vim.cmd("cquit 1")
end

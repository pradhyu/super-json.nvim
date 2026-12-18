# Architecture & Functional Specification — `super-json.nvim`

`super-json.nvim` is a pure-Lua (with optional `jq` CLI integration) **JSON Workbench & Markdown-to-JSON Engine** for Neovim (`>= 0.10`), designed for zero-lag exploration, querying, validation, diffing, and Markdown-table-driven JSON authoring.

> **Status:** Living specification (`v0.2.0`) — includes Core JSON Workbench, Markdown-to-JSON, and the **DuckDB-Native Pure-Lua Analytics & Tabular Visualization Suite**.

---

## 1. Architectural Goals & Design Invariants

1. **Exact-Span Order-Preserving AST (`core/parser.lua`)**:
   - Instead of relying on `vim.json.decode` (which drops key insertion order and source coordinates) or brittle Treesitter query versions, all inspection, JSONPath resolution, Tree Explorer jumping, and diagnostic mapping run on a pure-Lua recursive-descent JSON parser returning exact 1-indexed `(start_line, start_col, end_line, end_col, start_offset, end_offset)` spans.
2. **100% Pure Lua + DuckDB Only (Zero Other External Dependencies)**:
   - Every core feature — parsing, formatting, sorting, JSONPath resolution, JSON Schema validation, semantic diffing, and Markdown-to-JSON conversion — runs natively in pure LuaJIT inside Neovim.
   - Analytics, CSV-style 2D tabular visualization, folder/glob multi-file querying, `SUMMARIZE` profiling, `UNNEST` drill-down, and ad-hoc SQL are powered natively by **DuckDB** (`duckdb` CLI), communicating via a **pure-Lua persistent in-memory worker** (`vim.fn.jobstart` + sentinel-framed JSON stdout decoded via `vim.json.decode` — no Python, no Node.js, no bash scripts, no SQLite, and no required Neovim plugins).
   - When `jq` is available on `$PATH`, the live `jq` Query Playground runs `jq` asynchronously via `vim.system`; if `jq` is absent, it falls back to `core/jsonpath.eval_simple_query`.
3. **Non-Blocking UI & Cursor Safety**:
   - `ui/breadcrumb.lua` caches parsed ASTs per `(bufnr, changedtick)` and guards buffers exceeding `15,000` lines from synchronous `CursorMoved` reparsing.
   - `ui/jq_playground.lua` and `ui/md_preview.lua` debounce live re-evaluation via `vim.uv.new_timer()` (`120ms` / `180ms` default) and clean up timers/augroups on close or `BufWipeout`.
4. **Full Compatibility with `pradhyu/markdown-json`**:
   - The Markdown-to-JSON engine mirrors the YAML frontmatter defaults, `schema:` validation, `camelCase` heading naming, dot-notation expansion, `[]` array accumulation, type inference, and ```` ```test ```` fenced block model of the VS Code `markdown-json` extension.

---

## 2. Module Layout

```text
super-json.nvim/
├── README.md
├── SPEC.md
├── LICENSE
├── images/
│   ├── tree-and-jsonpath.png
│   ├── jq-playground.png
│   └── markdown-to-json.png
├── examples/
│   ├── sample-api.json
│   ├── sample-schema.json
│   ├── test-examples.md
│   └── medical-claim-example.md
├── plugin/
│   └── super_json.lua                # :SuperJson (with completion) & :SuperJsonReload
├── lua/
│   └── super_json/
│       ├── init.lua                  # Public API, setup(), keymap registration, Action Hub, reload()
│       ├── config.lua                # Defaults & vim.tbl_deep_extend setup()
│       ├── core/
│       │   ├── parser.lua            # Recursive-descent JSON AST parser + stats + ast_to_lua()
│       │   ├── formatter.lua         # AST & Lua JSON serializer, format, minify, sort, escape/unescape
│       │   ├── jsonpath.lua          # Cursor -> JSONPath / jq-path, JSON Pointer lookup, fallback query
│       │   ├── schema.lua            # Pure-Lua JSON Schema validator + vim.diagnostic bridge
│       │   ├── md_to_json.lua        # YAML frontmatter + Markdown table + ```test block -> JSON engine
│       │   ├── jq.lua                # Async/sync vim.system jq runner + Lua path fallback
│       │   ├── diff.lua              # Normalized key-sorted semantic JSON diff (disk & clipboard)
│       │   └── duckdb/
│       │       ├── engine.lua        # Persistent in-memory DuckDB worker (vim.fn.jobstart + JSON sentinel)
│       │       ├── sources.lua       # Single file, buffer, JSONL, .json.gz & folder/glob loader (vim.uv/vim.fs)
│       │       └── views.lua         # STRUCT dot-flattening, UNNEST stack, WHERE/ORDER/SUMMARIZE/COPY builders
│       └── ui/
│           ├── tree.lua              # Interactive collapsible JSON Tree Explorer (sidebar/float)
│           ├── jq_playground.lua     # 2-pane floating live jq Query Playground with history
│           ├── md_preview.lua        # Side-by-side Markdown->JSON & live auto-sync preview + diagnostics
│           ├── inspector.lua         # Floating JSON Inspector HUD with stats & one-key launchers
│           ├── breadcrumb.lua        # Live JSONPath winbar breadcrumb with changedtick cache
│           ├── editor_hl.lua         # Ephemeral rainbow nesting/field colors & zebra rows for JSON edit buffers
│           ├── table_view.lua        # CSV-style 2D virtualized tabular viewport over DuckDB
│           ├── analytics_modals.lua  # AutoFilter, Value Frequency histogram, SUMMARIZE profile & Record card
│           └── sql_playground.lua    # 2-pane floating live DuckDB SQL Analytics Playground
└── tests/
    ├── test_super_json_spec.lua      # Headless Neovim core test suite (9 test cases)
    └── test_duckdb_analytics_spec.lua# Headless Neovim DuckDB engine, folder glob, filter, UNNEST & UI tests
```

---

## 3. Implemented Subsystems

### 3.1 JSON AST Parser (`lua/super_json/core/parser.lua`)
* **AST Node Shape:**
  * Common fields: `type` (`"object" | "array" | "string" | "number" | "boolean" | "null"`), `start_offset`, `end_offset`, `start_line`, `start_col`, `end_line`, `end_col`.
  * `object`: `entries = { { key, key_node, value }, ... }` (preserves source key order) and `map = { [key] = value_node }`.
  * `array`: `items = { node, ... }`.
  * `number`: `value` (Lua number) + `raw` (exact source literal).
  * `string`: decoded UTF-8 string (including `\uXXXX` and UTF-16 surrogate pairs).
  * `null`: sentinel `parser.NULL`.
* **Error Reporting:** Returns `nil, { message, line, col, offset }` on strict RFC 8259 violations (unterminated strings/containers, bad escapes, malformed numbers, trailing tokens).
* **Utilities:**
  * `parser.ast_to_lua(node)` — converts AST to plain Lua tables (`vim.NIL` for `null`).
  * `parser.stats(ast)` — counts `nodes`, `objects`, `arrays`, `strings`, `numbers`, `booleans`, `nulls`, `keys`, and `max_depth`.

### 3.2 Formatter & Transforms (`lua/super_json/core/formatter.lua`)
* `formatter.encode_ast(node, { indent, sort_keys })` — serializes AST preserving key order unless `sort_keys = true`.
* `formatter.encode_lua(val, { indent, sort_keys })` — serializes Lua tables using metatables `as_array(t, len)` and `as_object(t, key_order)` to handle empty arrays, arrays containing `nil`/`vim.NIL`, and ordered object keys cleanly.
* `formatter.format(src, opts)` — pretty-print with configurable `indent` (default `2`) and optional recursive alphabetical key sorting.
* `formatter.minify(src)` — single-line compact JSON output (`indent = 0`).
* `formatter.escape(src)` / `formatter.unescape(src)` — wrap raw text into a JSON string literal or decode a JSON string literal back to raw text.

### 3.3 JSONPath & Pointer Engine (`lua/super_json/core/jsonpath.lua`)
* `path_at_position(ast, line, col)` — resolves the deepest AST node containing the 1-indexed cursor position (matching key span, separator gap, or value span).
* `format_jsonpath(segments)` — emits standard JSONPath (`$.claims[0].patient["first-name"]`).
* `format_jq_path(segments)` — emits valid `jq` filter path (`.claims[0].patient["first-name"]`).
* `find_by_pointer(ast, pointer)` — resolves RFC 6901 JSON Pointers (`/invalidTable/1/id`, handling `~0`/`~1` escapes) to AST nodes for line-exact diagnostic placement.
* `eval_simple_query(ast, query)` — pure-Lua query evaluator supporting `.`, `.a.b`, `.a[0]`, negative array indices `.a[-1]`, `.a[]`, and bracketed string keys `.["foo-bar"]`.

### 3.4 Pure-Lua JSON Schema Validator (`lua/super_json/core/schema.lua`)
* **Supported Keywords:**
  * Types: `type` (string or union array; treats `integer` as compatible with `number`), `enum`, `const`.
  * Strings: `minLength`, `maxLength`, `pattern` (`vim.regex` `\v` with Lua pattern fallback), `format` (`email`, `date`, `date-time`, `uri`, `uuid`, `ipv4`).
  * Numbers: `minimum`, `maximum`, `exclusiveMinimum`, `exclusiveMaximum`.
  * Arrays: `minItems`, `maxItems`, `items`.
  * Objects: `required`, `properties`, `additionalProperties = false`.
* **Diagnostics Bridge:**
  * `set_diagnostics(bufnr, ast, parse_err, schema_errors)` maps each JSON Pointer error to its exact AST line/column via `vim.diagnostic.set` under namespace `super_json_diagnostics`.
  * Auto-detects local `"$schema"` paths relative to the JSON file's directory during `:SuperJson validate`.

### 3.5 Markdown-to-JSON Engine (`lua/super_json/core/md_to_json.lua`)
* **YAML Frontmatter Parser (`parse_yaml`):** Indentation-aware pure-Lua YAML parser supporting nested mappings, block lists (`- item`), flow objects (`{ type: "integer", minimum: 0 }`), flow arrays (`["a", "b"]`), quoted/unquoted strings, booleans, numbers, and `#` comments.
* **Global Defaults & Schema Split:** Extracts `schema` for validation and strips it from defaults; deep-clones remaining frontmatter keys into every converted table row. If no tables exist, outputs defaults directly.
* **Table Extraction & Naming:**
  * Skips fenced code blocks when scanning top-level pipe tables.
  * Preceding heading (`#`–`######`) converts via `camel_case()` into top-level array key (`# User Tests` → `userTests`); falls back to `table1`, `table2`, etc.
* **Cell & Header Mapping:**
  * Dot-notation headers (`user.contact.email`) recursively build nested objects while preserving column insertion order.
  * Array headers (`tags[]`, `diagnosisCodes[]`) push values into an ordered JSON array across repeated columns (preserving `null` for empty cells).
  * Type inference order: empty → `null`, `true`/`false` → `boolean`, numeric literal → `number`, `{...}`/`[...]` JSON → parsed object/array, fallback → trimmed `string`.
* **Fenced ```` ```test ```` Block Evaluator (`convert_test_blocks`):** Extracts and converts every ```` ```test ```` block with source line ranges and per-block validation status.

### 3.6 `jq` Engine & Semantic Diff (`core/jq.lua`, `core/diff.lua`)
* `jq.run_sync(json_text, query)` / `jq.run_async(json_text, query, cb)` — spawns `config.options.jq_bin` via `vim.system` with stdin piping, falling back to `jsonpath.eval_simple_query` if `jq` is missing.
* `diff.diff_with_disk(bufnr)` / `diff.diff_with_clipboard(bufnr)` — normalizes both JSON inputs (`indent = 2`, `sort_keys = true`), short-circuits with an info notification if semantically identical, otherwise opens a scratch `tabnew` + `vnew` with `windo diffthis` and `q` to close.

### 3.7 Interactive UI Modules (`lua/super_json/ui/`)
1. **JSON Tree Explorer (`ui/tree.lua`)**:
   * Renders in `right` / `left` vertical split or centered `float`.
   * Highlights keys, indices, strings, numbers, booleans, nulls, fold icons (`▾`/`▸`), and container counts (`{ N }`, `[ N ]`).
   * Keymaps: `<CR>` toggle/jump, `l`/`h` expand/collapse, `E`/`C` expand/collapse all, `o`/`g` jump to source (focus/preview), `y`/`Y` yank JSONPath/`jq` path, `/` live filter, `r` refresh, `q`/`<Esc>` close.
2. **Live `jq` Query Playground (`ui/jq_playground.lua`)**:
   * 2-pane centered floating UI: 1-line filter prompt above a multi-line syntax-highlighted JSON output pane.
   * Debounced live evaluation on `TextChanged`/`TextChangedI`; `<CR>` records history; `<Tab>` switches pane focus; `<C-y>` yank, `<C-s>` open in split, `<C-r>` replace source buffer, `<C-p>`/`<C-n>` history, `q`/`<Esc>` close.
3. **Markdown → JSON Preview (`ui/md_preview.lua`)**:
   * Opens side-by-side (`vertical`, `horizontal`, or `float`) JSON buffer; auto-detects ```` ```test ```` blocks when no top-level tables exist.
   * Live mode (`:SuperJson md_live` / `<leader>jM`) attaches debounced `TextChanged`/`TextChangedI`/`BufWritePost` autocmds to auto-sync the JSON split.
   * Displays winbar status (`✓ Schema Valid` / `⚠ N Schema Error(s)`), sets buffer diagnostics, and appends inline virtual error lines beneath the JSON output.
   * Keymaps in output pane: `y` yank JSON, `w` save to `.json` file with path completion, `q` close.
4. **Inspector HUD (`ui/inspector.lua`)**:
   * Centered floating summary of validity, byte/line size, root type, max depth, node/scalar breakdown, cursor JSONPath & `jq` path, plus single-key action launchers (`t`, `q`, `f`, `m`, `s`, `v`, `y`, `d`, `M`, `<Esc>`).
5. **JSONPath Breadcrumb (`ui/breadcrumb.lua`)**:
   * Auto-attaches to `*.json` / `*.jsonc` on `BufEnter`, `CursorMoved`, `BufWritePost` and renders `󰘦 $.path [type]` in `winbar` (or `Invalid JSON (L:C)` on parse error).

### 3.8 DuckDB-Native Pure-Lua Analytics & CSV-Style Tabular Suite (`core/duckdb/*`, `ui/table_view.lua`, `ui/analytics_modals.lua`, `ui/sql_playground.lua`)
1. **Persistent In-Memory DuckDB Worker (`core/duckdb/engine.lua`)**:
   * Spawns one persistent `duckdb :memory:` process per session using `vim.fn.jobstart` with a serialized request queue and sentinel framing (`.print __SUPER_JSON_END_<seq>__`) over JSON mode (`.mode json`).
   * Sub-5ms query turnaround after initial ingestion, zero temp database files, full async UI callbacks + synchronous test/export helper, and automatic teardown on `BufWipeout`/`VimLeavePre`.
2. **Universal Single-File, JSONL & Folder/Glob Ingestion (`core/duckdb/sources.lua`)**:
   * Pure-Lua recursive directory discovery via `vim.uv.fs_scandir` (zero external `find`/`fd` shell calls).
   * Loads single `.json` / `.jsonl` / `.ndjson` / `.json.gz` files, unsaved Neovim buffers, or entire folders/globs (`**/*.{json,jsonl,ndjson}`) with `read_json_auto(..., union_by_name=true, filename=true, hive_partitioning=true)`.
   * Automatically detects wrapper objects containing `LIST<STRUCT<...>>` arrays (e.g., `$.claims`) so opening a structured API response jumps directly into its tabular dataset while allowing 1-key switching (`R`) across multiple arrays or raw root.
3. **Dynamic `STRUCT` Flattening, `UNNEST` Stack & SQL Builders (`core/duckdb/views.lua`)**:
   * Introspects `DESCRIBE` to expand `STRUCT` columns into dot-notation views (`patient.firstName`, `provider.npi`) up to configurable `flatten_depth` (adjustable live via `d`/`D`).
   * Maintains a drill-down `view_stack`: pressing `u` or `<CR>` on a `LIST` column runs `UNNEST(col)` into a child view; `<BS>` pops back up the stack.
   * Builds safe SQL for multi-column AutoFilters (`IN`, `=`, `!=`, `>`, `>=`, `<`, `<=`, `ILIKE`, `regexp_matches`, `IS NULL`), global cross-column grep, sorting, per-column stats (`COUNT`, `DISTINCT`, `NULL%`, `SUM`, `AVG`, `MEDIAN`, `MIN`, `MAX`), `GROUP BY` frequencies, native `SUMMARIZE`, and `COPY TO` (`.csv`, `.parquet`, `.json`).
4. **CSV-Style 2D Virtual Tabular Viewport (`ui/table_view.lua`)**:
   * Windowed DuckDB pagination (`LIMIT/OFFSET`), sticky frozen column headers with DuckDB type tags, sort/filter/pin badges, alternating row backgrounds (`zebra_rows`, live toggle `gz`), alternating column tints (`zebra_columns`), optional per-column rainbow palette (`rainbow_columns`, live toggle `gr`, customizable `rainbow_palette`), active row crosshair, highlighted active cell, right-aligned numbers, and live footer summary bar.
   * One-key filters (`f` AutoFilter, `fv` `==`, `fx` `!=`, `/` search, `F` / `<C-f>` clear), sort (`s`/`S`), pin/hide/jump (`gp`/`gh`/`gH`/`gc`), visual toggles (`gr` rainbow columns, `gz` alternating rows), nested drill-down (`<CR>`/`u`/`<BS>`/`K`/`d`/`D`/`R`), analytics (`gv` frequencies, `gs` `SUMMARIZE`, `gq` SQL playground), and export (`yc`/`ym`/`yj`/`X`).
5. **Analytics Modals & Live DuckDB SQL Playground (`ui/analytics_modals.lua`, `ui/sql_playground.lua`)**:
   * Floating Excel-style AutoFilter checklist + condition input, Value Frequency histogram (`<CR>` to filter grid), full `SUMMARIZE` dataset profile grid, and vertical Record/JSON card.
   * 2-pane floating DuckDB SQL Playground against `raw_data` and `flat_data` with live Table (`<C-t>`) vs JSON (`<C-j>`) preview, query history, `<C-o>` to promote query results into the interactive 2D Table View, and `<C-w>` to export via `COPY TO`.

---

## 4. Configuration Schema (`lua/super_json/config.lua`)

```lua
{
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
    rainbow = false, -- rainbow keys/brackets in JSON & rainbow fields in JSONL (<leader>jr)
    zebra_rows = true, -- alternating row background in JSON edit buffers (<leader>jz)
    rainbow_palette = nil, -- optional custom hex palette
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
    rainbow_palette = nil, -- optional custom hex color list for rainbow columns
    sql_debounce_ms = 180,
  },
}
```

---

## 5. Commands & Keymaps Surface

* **User Commands:**
  * `:SuperJson [hub|tree|jq|md|md_live|table|dir|glob|profile|sql|freq|export|format|minify|sort|validate|schema|path|jq_path|diff|diff_clipboard|escape|unescape|inspect|breadcrumb|reload]`
  * `:SuperJsonReload`
* **Default Keymaps (`<leader>j*`):** `jh` (hub), `jt` (tree), `jT` (DuckDB 2D Table View), `jG` (Folder/Glob DuckDB Analytics), `ja` (DuckDB `SUMMARIZE` Profile), `jS` (Live DuckDB SQL Playground), `jX` (Export CSV/Parquet/JSON), `jq` (jq playground), `jm` (md convert), `jM` (md live), `jf` (format), `jF` (minify), `js` (sort), `jv` (validate), `jV` (schema file), `jy` (yank JSONPath), `jY` (yank jq path), `jd` (diff disk), `jD` (diff clipboard), `je` (escape), `jE` (unescape), `ji` (inspector), `jb` (breadcrumb).
* **Namespace Compatibility:** Deliberately avoids `<leader>jp` and `<leader>jP` (reserved for `neovim-json-visualizer` / `JsonPlot`).

---

## 6. Verification & Test Coverage

Headless test runner (`tests/test_super_json_spec.lua`):

```bash
nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/test_super_json_spec.lua" -c "qa!"
```

Currently covers 9 test suites:
1. AST parsing with key-order preservation, exact line/col spans, and node stats.
2. Accurate syntax error line/column reporting.
3. Pretty-formatting, recursive key sorting, minification, and string escape/unescape.
4. Cursor-to-JSONPath / `jq`-path resolution and RFC 6901 JSON Pointer lookup.
5. JSON Schema validation (`type`, `required`, `format`, `pattern`, `minimum`, multi-error aggregation).
6. Markdown-to-JSON conversion (YAML frontmatter defaults, `camelCase` headings, dot-notation, `[]` arrays, type inference).
7. ```` ```test ```` fenced block extraction and schema failure reporting.
8. `jq` synchronous filter execution.
9. Buffer formatting, Tree Explorer toggle, and Inspector HUD lifecycle.

---

## 7. Planned Enhancements & Expansion Slots

*(Add your upcoming requirements below — these are candidate next iterations to build on the current architecture.)*

- [ ] **JSON → Markdown Table Reverse Converter** — Convert JSON arrays/objects back into dot-notation Markdown tables + YAML frontmatter.
- [ ] **Row Grouping in Markdown → JSON (`groupBy` / `lines[]`)** — Group multiple Markdown table rows sharing a key (e.g., `claimId`) into nested arrays of objects.
- [ ] **JSONC / JSON5 & JSONL (NDJSON) Support** — Strip `//` & `/* */` comments and trailing commas, plus per-line streaming view for `.jsonl` / `.ndjson` files.
- [ ] **In-Tree Editing** — Edit scalar values, rename keys, add/delete nodes directly inside the Tree Explorer with atomic write-back to the source JSON buffer.
- [ ] **Interactive Schema Generator** — Infer a draft JSON Schema directly from the current JSON buffer (`:SuperJson infer_schema`).
- [ ] **Fuzzy Key/Value Picker** — Telescope / `Snacks.picker` search across all JSONPaths + values in the current file with live jump preview.
- [ ] **External/HTTP `$schema` Fetching & Caching** — Resolve remote `https://` `$schema` URLs (e.g., SchemaStore) into `~/.cache/nvim/super-json/schemas/`.
- [ ] **JSON ↔ YAML / TOML / TypeScript Interface Conversion** — Bidirectional format conversion and type definition codegen.
- [ ] **Visual Range Formatting & Partial `jq` Filtering** — Run format, minify, or `jq` strictly on a visual selection (e.g., embedded JSON inside logs or Markdown).
- [ ] **Lualine / Statusline Component** — Export `require("super_json").statusline()` showing active JSONPath + validity badge.

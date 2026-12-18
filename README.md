# super-json.nvim

An all-in-one **JSON Workbench**, **DuckDB Analytics & CSV-Style Tabular Visualizer**, and **Markdown-to-JSON** engine for Neovim (`>= 0.10`) — 100% pure Lua with native **DuckDB** integration for querying single JSON/JSONL files or entire folders (`**/*.json`, `*.jsonl`, `*.json.gz`) at interactive speed.

![JSON Tree Explorer and live JSONPath breadcrumb in Neovim](images/tree-and-jsonpath.png)

---

## Features

* **DuckDB-Powered CSV-Style 2D Table View (`<leader>jT`) & Folder/Glob Analytics (`<leader>jG`)** — Visualize any JSON, JSONL/NDJSON, `.json.gz`, or **entire directory of JSON files** (`union_by_name=true`, `filename=true`, `hive_partitioning=true`) as a virtualized spreadsheet grid:
  * **100% Pure Lua + DuckDB Only:** Talks to one persistent in-memory `duckdb :memory:` worker via `vim.fn.jobstart` + `vim.json.decode` (< 5 ms interactive queries, zero Python/Node/bash wrappers).
  * **Smart Nesting Controls:** Auto-detects wrapper arrays (`$.claims`), flattens `STRUCT` columns into dot-notation (`patient.email`) with live depth toggle (`d`/`D`), and explodes `LIST` arrays with one-key **`UNNEST`** (`u` / `<CR>`, `<BS>` to pop back).
  * **Instant Filtering & Sorting:** Excel-style AutoFilter checklist + expressions (`f`), quick cell `==` (`fv`) / `!=` (`fx`), global search (`/`), type-aware sorting (`s`/`S`), column pinning (`gp`), hiding (`gh`), and fuzzy column jump (`gc`).
  * **One-Key Analytics:** Live column footer (`COUNT`, `DISTINCT`, `NULL`, `SUM`, `AVG`, `MEDIAN`, `MIN`, `MAX`), Value Frequency histogram (`gv` with `<CR>` to filter), native DuckDB `SUMMARIZE` dataset profile (`gs` / `<leader>ja`), Live DuckDB SQL Playground (`gq` / `<leader>jS`), and `COPY TO` export (`X` / `<leader>jX` → `.csv`, `.parquet`, `.json`, or handoff to `super-csv.nvim`).
* **Interactive JSON Tree Explorer (`<leader>jt`)** — Collapsible sidebar or floating tree with type-colored values, array/object counts, live filtering (`/`), expand/collapse all (`E`/`C`), instant jump-to-source (`o`/`g`), and one-key JSONPath (`y`) / `jq` path (`Y`) yanking.
* **Live `jq` Query Playground (`<leader>jq`)** — 2-pane floating filter prompt + real-time debounced JSON output powered by `jq` (with a zero-dependency pure-Lua path evaluator fallback if `jq` is not installed). Yank output (`<C-y>`), open in a split (`<C-s>`), replace buffer (`<C-r>`), or browse query history (`<C-p>`/`<C-n>`).
* **Live JSONPath Breadcrumb & Yanking (`<leader>jb`, `<leader>jy`, `<leader>jY`)** — Displays the exact `$.claims[0].patient.email [string]` path under your cursor in the winbar (backed by a `changedtick`-cached recursive-descent JSON AST parser with exact line/column spans).
* **Markdown → JSON Converter & Live Preview (`<leader>jm`, `<leader>jM`)** — Full Neovim implementation compatible with [`pradhyu/markdown-json`](https://github.com/pradhyu/markdown-json):
  * YAML frontmatter global defaults + embedded `schema:` extraction
  * `camelCase` table naming from preceding Markdown headings (`# User Tests` → `userTests`)
  * Hierarchical dot-notation (`user.contact.email`) and repeated `[]` array columns (`diagnosisCodes[]`)
  * Automatic type inference (`null`, `boolean`, `number`, inline JSON `{...}`/`[...]`, `string`)
  * Evaluates both full Markdown documents and fenced ```` ```test ```` blocks with live debounced side-by-side sync, schema status winbar, and inline diagnostic virtual lines.
* **Pure-Lua JSON Schema Validation (`<leader>jv`, `<leader>jV`)** — Validates JSON buffers against local `"$schema"` references, prompted schema files, or Markdown frontmatter `schema:` blocks (`type`, `required`, `properties`, `items`, `enum`, `const`, `minimum`/`maximum`, `minLength`/`maxLength`, `minItems`/`maxItems`, `pattern`, `format` (`email`, `date`, `date-time`, `uri`, `uuid`, `ipv4`), `additionalProperties`) with exact line-mapped Neovim diagnostics.
* **Format, Minify, Sort Keys & Escape/Unescape (`<leader>jf`, `<leader>jF`, `<leader>js`, `<leader>je`, `<leader>jE`)** — Deterministic formatting preserving original key order by default, or recursive alphabetical key sorting on demand.
* **Semantic Normalized JSON Diff (`<leader>jd`, `<leader>jD`)** — Normalizes formatting and recursively sorts keys before opening a Neovim `diffsplit` against the saved file on disk or the system clipboard.
* **JSON Inspector HUD (`<leader>ji`)** — Floating stats overlay (size, lines, node counts, max depth, cursor paths) with one-key action launchers.

---

## Screenshots

### DuckDB CSV-Style 2D Table View (`<leader>jT` / `<leader>jG`)

![DuckDB CSV-style 2D table view across multiple JSON and JSONL files](images/duckdb-table-view.png)

### Live DuckDB SQL Analytics Playground (`<leader>jS`)

![Live DuckDB SQL Analytics Playground in Neovim](images/duckdb-sql-analytics.png)

### Live `jq` Query Playground (`<leader>jq`)

![Live jq Query Playground in Neovim](images/jq-playground.png)

### Markdown → JSON Live Auto-Sync Preview (`<leader>jM`)

![Markdown to JSON live preview split in Neovim](images/markdown-to-json.png)

---

## Installation

### [lazy.nvim](https://github.com/folke/lazy.nvim)

```lua
{
  "pradhyu/super-json.nvim",
  ft = { "json", "jsonc", "jsonl", "ndjson", "markdown" },
  cmd = { "SuperJson", "SuperJsonReload" },
  opts = {
    indent = 2,
    jq_bin = "jq",
    -- Optional top-level shorthands apply to BOTH Table View and JSON Edit View:
    -- rainbow_columns = true,
    -- zebra_rows = true,
    editor = {
      rainbow = false,    -- rainbow keys/brackets in JSON & rainbow fields in JSONL (<leader>jr)
      zebra_rows = true,  -- alternating row background in JSON edit buffers (<leader>jz)
    },
    analytics = {
      duckdb_bin = "duckdb",
      flatten_depth = 2,
      union_by_name = true,
      include_filename = true,
      hive_partitioning = true,
      zebra_columns = true,
      zebra_rows = true, -- alternating row background shading (toggle live with `gz` / `<leader>jz`)
      rainbow_columns = false, -- distinct rainbow color per column (toggle live with `gr` / `<leader>jr`)
      -- rainbow_palette = { "#7aa2f7", "#9ece6a", "#e0af68", "#bb9af7", "#2ac3de", "#f7768e", "#ff9e64", "#73daca" },
    },
    tree = {
      position = "right", -- "left" | "right" | "float"
      width = 44,
      expand_depth = 2,
    },
    breadcrumb = {
      enabled = true,
      auto_attach = true,
    },
    md_preview = {
      split = "vertical", -- "vertical" | "horizontal" | "float"
      auto_sync = true,
      show_diagnostics = true,
    },
  },
}
```

### Local Development

```lua
{
  "pradhyu/super-json.nvim",
  dir = vim.fn.expand("~/git/super-json.nvim"),
  main = "super_json",
  ft = { "json", "jsonc", "markdown" },
  cmd = { "SuperJson", "SuperJsonReload" },
  opts = {},
}
```

---

## Keymaps

All default keymaps use the `<leader>j` prefix (configurable via `keymaps.prefix` or disabled with `keymaps.enabled = false`):

| Keymap | Command | Description |
| :--- | :--- | :--- |
| `<leader>jh` | `:SuperJson hub` | Open SuperJson Action Hub picker |
| `<leader>jt` | `:SuperJson tree` | Toggle collapsible JSON Tree Explorer |
| `<leader>jT` | `:SuperJson table [path]` | Open DuckDB CSV-Style 2D Table View |
| `<leader>jG` | `:SuperJson dir [dir] [glob]` | Load folder/glob of JSON & JSONL files into DuckDB |
| `<leader>ja` | `:SuperJson profile` | Run DuckDB `SUMMARIZE` statistical dataset profile |
| `<leader>jS` | `:SuperJson sql [query]` | Open Live DuckDB SQL Analytics Playground |
| `<leader>jX` | `:SuperJson export [csv\|parquet\|json]` | Export filtered dataset via DuckDB `COPY TO` |
| `<leader>jq` | `:SuperJson jq [filter]` | Open Live `jq` Query Playground |
| `<leader>jm` | `:SuperJson md` | Convert Markdown tables to JSON side-by-side |
| `<leader>jM` | `:SuperJson md_live` | Toggle Live Auto-Sync Markdown → JSON Preview |
| `<leader>jf` | `:SuperJson format` | Format / Prettify JSON (preserves key order) |
| `<leader>jF` | `:SuperJson minify` | Minify JSON to single line |
| `<leader>js` | `:SuperJson sort` | Format & recursively sort object keys |
| `<leader>jv` | `:SuperJson validate [schema]` | Validate JSON syntax & `$schema` (with diagnostics) |
| `<leader>jV` | `:SuperJson schema` | Validate JSON against a chosen schema file |
| `<leader>jy` | `:SuperJson path` | Yank JSONPath under cursor (`$.a.b[0].c`) |
| `<leader>jY` | `:SuperJson jq_path` | Yank `jq` path under cursor (`.a.b[0].c`) |
| `<leader>jd` | `:SuperJson diff` | Semantic normalized diff vs saved file on disk |
| `<leader>jD` | `:SuperJson diff_clipboard` | Semantic normalized diff vs clipboard |
| `<leader>je` | `:SuperJson escape` | Escape buffer text into a JSON string literal |
| `<leader>jE` | `:SuperJson unescape` | Unescape a JSON string literal |
| `<leader>ji` | `:SuperJson inspect` | Open Floating JSON Inspector HUD |
| `<leader>jb` | `:SuperJson breadcrumb` | Toggle JSONPath winbar breadcrumb |
| `<leader>jr` | `:SuperJson rainbow` | Toggle rainbow colors (Table View & JSON/JSONL Edit View) |
| `<leader>jz` | `:SuperJson zebra` | Toggle alternating row backgrounds (Table View & JSON/JSONL Edit View) |
| — | `:SuperJsonReload` | Hot-reload plugin Lua modules without restarting |

### Inside DuckDB 2D Table View

| Key | Action |
| :--- | :--- |
| `h`/`j`/`k`/`l`, `<Tab>`/`<S-Tab>` | Navigate cells, rows, and columns |
| `f` / `fv` / `fx` | Column AutoFilter / filter `==` cell / filter `!=` cell |
| `/` / `F` / `<C-f>` | Global search / clear column filter / clear all filters |
| `s` / `S` | Sort ascending `▲` / descending `▼` |
| `u` / `<CR>` / `<BS>` | `UNNEST` array column / drill-down / pop view stack |
| `d` / `D` / `R` / `K` | Adjust `STRUCT` flatten depth / switch root array / inspect JSON card |
| `gv` / `gs` / `gq` | Value frequency histogram / DuckDB `SUMMARIZE` profile / Live SQL Playground |
| `gp` / `gh` / `gH` / `gc` | Pin column / hide column / unhide all / fuzzy jump to column |
| `gr` / `gz` | Toggle rainbow column colors / alternating row background shading |
| `ym` / `X` / `q` | Yank Markdown table / Export CSV, Parquet, or JSON / Close |

### Inside Tree Explorer

| Key | Action |
| :--- | :--- |
| `<CR>` | Toggle container node / jump to leaf in source |
| `l` / `h` | Expand / collapse current node |
| `E` / `C` | Expand all / collapse all |
| `o` / `g` | Jump to source line (with / without focusing source) |
| `y` / `Y` | Yank JSONPath / `jq` path of highlighted node |
| `/` | Filter tree nodes (empty string clears filter) |
| `r` | Refresh tree from source buffer |
| `q` / `<Esc>` | Close Tree Explorer |

### Inside Live `jq` Playground

| Key | Action |
| :--- | :--- |
| `<CR>` | Evaluate filter and record to session history |
| `<Tab>` | Toggle focus between filter prompt and output preview |
| `<C-y>` | Yank output JSON to clipboard |
| `<C-s>` | Open output JSON in a new split buffer |
| `<C-r>` | Replace source buffer with filtered output |
| `<C-p>` / `<C-n>` | Previous / next filter in history |
| `q` / `<Esc>` | Close playground |

---

## Markdown → JSON Syntax

Open any file in [`examples/`](examples/) (such as [`examples/test-examples.md`](examples/test-examples.md) or [`examples/medical-claim-example.md`](examples/medical-claim-example.md)) and run `<leader>jM` (`:SuperJson md_live`):

```markdown
---
environment: "Staging"
version: 1.0
schema:
  type: object
  required: ["userTests"]
  properties:
    userTests:
      type: array
      items:
        type: object
        required: ["id", "user"]
        properties:
          id: { type: "integer" }
---

# User Tests

| id  | user.first_name | user.last_name | tags[] | tags[] | active |
|-----|-----------------|----------------|--------|--------|--------|
| 101 | John            | Doe            | admin  | ops    | true   |
```

* Preceding headings become `camelCase` top-level keys (`# User Tests` → `"userTests"`).
* Dot-notation columns expand into nested objects (`user.first_name` → `{"user": {"first_name": "John"}}`).
* Repeated `[]` columns accumulate into arrays (`tags[]` → `["admin", "ops"]`).
* Fenced ```` ```test ```` blocks are automatically detected and evaluated with inline schema validation diagnostics.

---

## Running Tests

```bash
nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/test_super_json_spec.lua" -c "qa!"
nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/test_duckdb_analytics_spec.lua" -c "qa!"
```

---

## Requirements

* **Neovim:** `>= 0.10.0`
* **`duckdb`** *(for Analytics, 2D Table View, Folder/Glob Querying & SQL Playground)* — e.g. `sudo pacman -S duckdb` (Arch), `brew install duckdb` (macOS), or download the official static binary. Everything else is 100% pure Lua.
* **`jq`** *(optional)* — Recommended for full `jq` filter expressions in the `jq` Playground; falls back automatically to pure-Lua JSONPath evaluation when unavailable.

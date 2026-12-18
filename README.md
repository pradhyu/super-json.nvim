# super-json.nvim

An all-in-one **JSON Workbench** and **Markdown-to-JSON** engine for Neovim (`>= 0.10`) — combining an interactive collapsible **JSON Tree Explorer**, live **`jq` Query Playground**, cursor **JSONPath Breadcrumb**, **JSON Schema Validator**, **Semantic Diff**, and **Live Markdown-Table-to-JSON Preview** in pure Lua (with optional `jq` CLI acceleration).

![JSON Tree Explorer and live JSONPath breadcrumb in Neovim](images/tree-and-jsonpath.png)

---

## Features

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
  ft = { "json", "jsonc", "markdown" },
  cmd = { "SuperJson", "SuperJsonReload" },
  opts = {
    indent = 2,
    jq_bin = "jq",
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
| — | `:SuperJsonReload` | Hot-reload plugin Lua modules without restarting |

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
```

---

## Requirements

* **Neovim:** `>= 0.10.0`
* **`jq`** *(optional)* — Recommended for full `jq` filter expressions in the Live Query Playground; falls back automatically to pure-Lua JSONPath evaluation when unavailable.

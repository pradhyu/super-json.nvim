-- Contextual `?` Help & Examples modal for every super-json.nvim view.
-- Press `?` in any view to see exact shortcuts + copyable examples; <Tab> cycles views.

local M = {}

local NS = vim.api.nvim_create_namespace("super_json_help")

local TOPIC_ORDER = {
  "table",
  "sql",
  "autofilter",
  "tree",
  "jq",
  "markdown",
  "global",
}

local TOPICS = {
  table = {
    title = "DuckDB 2D Table View",
    lines = {
      "NAVIGATION",
      "  h / j / k / l, Arrows     Move cell cursor across columns & rows",
      "  <Tab> / <S-Tab>           Next / previous column",
      "  0 / $                     First / last column",
      "  gg / G                    First row / last row (instant even on 50k+ rows)",
      "  <C-d> / <C-u>             Half-page down / up",
      "  gc                        Fuzzy jump to any column",
      "",
      "FILTERING & SORTING",
      "  f                         Open Excel-style AutoFilter (values + counts + expressions)",
      "  fv                        Quick filter: column == current cell value",
      "  fx                        Quick exclude: column != current cell value",
      "  /                         Global search across ALL columns (case-insensitive)",
      "  F                         Clear filter on current column",
      "  <C-f>                     Clear ALL filters and global search",
      "  s / S                     Sort current column Ascending ▲ / Descending ▼",
      "",
      "JSON NESTING, DRILL-DOWN & ANALYTICS",
      "  u                         UNNEST active [LIST] array column into rows",
      "  <CR>                      UNNEST if on [LIST], or open Record JSON Card",
      "  <BS>                      Pop back from UNNEST / SQL view stack",
      "  K                         Inspect full row or nested cell as pretty JSON",
      "  d / D                     Increase / decrease STRUCT dot-flattening depth",
      "  R                         Switch root array (e.g. $ vs $.claims)",
      "  gv                        Value Frequency histogram (<CR> filters grid to bucket)",
      "  gs                        Full DuckDB SUMMARIZE profile (min/q25/med/q75/avg/std/null%)",
      "  gq / gQ                   Toggle docked SQL bar ABOVE table / open floating SQL Playground",
      "",
      "MOUSE SHORTCUTS (with mouse=a)",
      "  Left-Click Column Header  Open AutoFilter directly on that column",
      "  Right-Click Column Header Toggle ASC ▲ / DESC ▼ sort on that column",
      "  Left-Click Top Banner     Toggle docked SQL query bar above table",
      "  Left-Click / Double-Click Select cell / inspect row JSON (or UNNEST [LIST])",
      "",
      "LAYOUT & EXPORT",
      "  gp / gh / gH              Pin column / hide column / unhide all columns",
      "  gr / gz                   Toggle rainbow column colors / alternating row backgrounds",
      "  ym                        Yank visible rows as Markdown table",
      "  X                         Export filtered dataset via DuckDB COPY TO (.csv/.parquet/.json)",
      "  ? / q                     Toggle this help / close Table View",
      "",
      "EXAMPLES (try in Docked SQL bar 'gq' or AutoFilter 'e')",
      "  Docked SQL shorthand (gq): patient.state=FL   |   patient.state = 'FL' AND amount > 500",
      '  AutoFilter expr (f -> e):  > 500   |  != DENIED  |  ~ ^CL-00  |  null  |  !null',
      '  SQL on flat_data (gq):     SELECT * FROM flat_data WHERE "patient.state" = \'FL\' LIMIT 50',
      '  SQL on raw_data  (gq):     SELECT * FROM raw_data WHERE patient.state = \'FL\' LIMIT 50',
    },
  },

  sql = {
    title = "Live DuckDB SQL Playground (gq / <leader>jS)",
    lines = {
      "DOCKED SQL BAR ABOVE TABLE (gq inside Table View)",
      "  <CR> (Normal) / <C-s>     Run SQL or shorthand filter & update the table right below!",
      "  <C-r>                     Reset table back to full unfiltered dataset",
      "  <Tab> / q / gq            Jump focus to table / hide docked SQL bar",
      "  Shorthand supported:      patient.state=FL  |  patient.state = 'FL' AND amount > 500",
      "",
      "FLOATING SQL PLAYGROUND (gQ / <leader>jS)",
      "  (typing in Insert mode)   Auto-runs live 180 ms after you stop typing!",
      "  <Esc> then <CR>           Run query immediately & save to history",
      "  <Tab>                     Switch focus between SQL editor and output pane",
      "  <C-t> / <C-j>             Toggle output format: ASCII Table / JSON",
      "  <C-o>                     Open query results in full interactive 2D Table View",
      "  <C-y>                     Yank output to system clipboard",
      "  <C-w>                     Export query result via COPY TO (.csv / .parquet / .json)",
      "  <C-p> / <C-n> (Insert)    Previous / next query in session history",
      "  ? (Normal) / <F1> (Ins)   Open this Help & SQL Examples modal",
      "  q / <Esc> (Normal)        Close SQL Playground",
      "",
      "TABLES AVAILABLE",
      "  flat_data                 Flattened columns — quote dotted names: \"patient.state\"",
      "  raw_data                  Original nested DuckDB STRUCTs — no quotes: patient.state",
      "",
      "DUCKDB SQL EXAMPLES",
      "  1) Filter flattened dotted column (use double quotes for column, single for string):",
      '     SELECT claimId, "patient.name", "patient.state", amount',
      '     FROM flat_data',
      '     WHERE "patient.state" = \'FL\' AND amount > 500',
      "     ORDER BY amount DESC LIMIT 25",
      "",
      "  2) Filter native STRUCT on raw_data (no double quotes needed):",
      "     SELECT claimId, patient.name, patient.state, amount",
      "     FROM raw_data",
      "     WHERE patient.state = 'FL' LIMIT 25",
      "",
      "  3) Group-by aggregations + MEDIAN & p95 latency:",
      '     SELECT "provider.specialty" AS spec, COUNT(*) AS n,',
      "            ROUND(SUM(amount), 2) AS total, ROUND(MEDIAN(amount), 2) AS med",
      "     FROM flat_data GROUP BY ALL ORDER BY total DESC",
      "",
      "  4) UNNEST array column & count top codes:",
      "     SELECT code, COUNT(*) AS cnt",
      "     FROM (SELECT unnest(diagnosisCodes) AS code FROM flat_data)",
      "     GROUP BY 1 ORDER BY 2 DESC LIMIT 10",
      "",
      "  5) Multi-file folder analytics (when opened with :SuperJson dir):",
      "     SELECT _file, COUNT(*) AS rows, ROUND(SUM(amount), 2) AS total",
      "     FROM flat_data GROUP BY ALL ORDER BY _file",
    },
  },

  autofilter = {
    title = "AutoFilter & Analytics Modals",
    lines = {
      "AUTOFILTER POPUP (f)",
      "  <Space>                   Toggle checkbox [x] / [ ] for highlighted value",
      "  <CR>                      Apply selected values (or highlighted row if none checked)",
      "  e                         Enter custom filter expression (see examples below)",
      "  a / c                     Select all / clear all checkboxes",
      "  ? / q / <Esc>             Toggle this help / cancel",
      "",
      "CUSTOM FILTER EXPRESSION EXAMPLES (press 'e')",
      "  > 500                     Numeric greater than 500 (also >=, <, <=)",
      "  = FL   or  == FL          Exact match",
      "  != DENIED                 Exclude value (keeps NULLs)",
      "  ~ ^CL-00[12]              Regular expression match (DuckDB regexp_matches)",
      "  null   or  !null          Filter NULL / NOT NULL values",
      "  marcus                    Case-insensitive substring match (ILIKE '%marcus%')",
      "",
      "VALUE FREQUENCY HISTOGRAM (gv) & SUMMARIZE PROFILE (gs)",
      "  <CR> (in gv)              Filter main 2D table to the highlighted value bucket",
      "  y                         Copy full frequency / SUMMARIZE table to clipboard",
      "  ? / q / <Esc>             Toggle this help / close modal",
    },
  },

  tree = {
    title = "JSON Tree Explorer (<leader>jt)",
    lines = {
      "TREE NAVIGATION & ACTIONS",
      "  <CR>                      Expand/collapse container, or jump to leaf line in source",
      "  l / h                     Expand / collapse current node",
      "  E / C                     Expand ALL / collapse ALL nodes",
      "  o / g                     Jump to source line (o focuses source, g previews)",
      "  y / Y                     Yank JSONPath ($.a.b[0]) / jq path (.a.b[0])",
      "  /                         Filter tree by key or value (empty string clears)",
      "  r                         Refresh tree after editing source buffer",
      "  ? / q / <Esc>             Toggle this help / close Tree Explorer",
      "",
      "TIPS",
      "  • Tree Explorer preserves original JSON key order via pure-Lua AST spans.",
      "  • Press 'y' on any node then paste into :SuperJson jq or scripts.",
    },
  },

  jq = {
    title = "Live jq Query Playground (<leader>jq)",
    lines = {
      "LIVE JQ PLAYGROUND SHORTCUTS",
      "  (typing in Insert mode)   Auto-runs live 120 ms after you stop typing",
      "  <CR>                      Evaluate & record filter to session history",
      "  <Tab>                     Switch focus between filter box and JSON output",
      "  <C-y>                     Yank output JSON to clipboard",
      "  <C-s>                     Open output JSON in a new vertical split",
      "  <C-r>                     Replace source buffer with filtered output",
      "  <C-p> / <C-n> (Insert)    Previous / next filter in history",
      "  ? (Normal) / <F1> (Ins)   Open this Help & jq Examples modal",
      "  q / <Esc> (Normal)        Close jq Playground",
      "",
      "JQ FILTER EXAMPLES",
      "  .claims[0].patient                       Extract nested object",
      '  [.claims[] | select(.amount > 100)]      Filter array elements',
      "  [.claims[] | {id: .claimId, amt: .amount}]  Project custom fields",
      "  .claims | map(.amount) | add             Sum numeric values",
      "  group_by(.status) | map({s: .[0].status, n: length})  Group & count",
    },
  },

  markdown = {
    title = "Markdown -> JSON Preview (<leader>jm / <leader>jM)",
    lines = {
      "SHORTCUTS (inside JSON output pane)",
      "  y                         Yank converted JSON to clipboard",
      "  w                         Save converted JSON to a .json file",
      "  ? / q                     Toggle this help / close preview split",
      "",
      "SYNTAX REFERENCE",
      "  YAML frontmatter (---)    Global defaults cloned into every row; 'schema:' validates",
      "  # My Table Heading        Becomes camelCase JSON array key ('myTableHeading')",
      "  user.contact.email        Dot-notation expands into nested objects",
      "  tags[] | tags[]           Repeated [] columns accumulate into JSON arrays",
      "  ```test ... ```           Fenced test blocks auto-evaluated with schema diagnostics",
      "",
      "EXAMPLE MARKDOWN",
      "  ---",
      '  environment: "Staging"',
      "  ---",
      "  # User Tests",
      "  | id  | user.name | tags[] | tags[] | active |",
      "  |-----|-----------|--------|--------|--------|",
      "  | 101 | Alice     | admin  | ops    | true   |",
    },
  },

  global = {
    title = "Global Keymaps & Commands (:SuperJson)",
    lines = {
      "DUCKDB ANALYTICS & TABULAR VIEW",
      "  <leader>jT   :SuperJson table [file]     CSV-style 2D Table View (single JSON / JSONL)",
      "  <leader>jG   :SuperJson dir [dir] [glob] Load folder of .json / .jsonl / .gz into DuckDB",
      "  <leader>ja   :SuperJson profile          DuckDB SUMMARIZE statistical dataset profile",
      "  <leader>jS   :SuperJson sql [query]      Live DuckDB SQL Analytics Playground",
      "  <leader>jX   :SuperJson export [fmt]     Export via DuckDB COPY TO (csv/parquet/json)",
      "",
      "JSON WORKBENCH & MARKDOWN-TO-JSON",
      "  <leader>jh   :SuperJson hub              Action Hub picker (all actions)",
      "  <leader>jt   :SuperJson tree             Toggle collapsible JSON Tree Explorer",
      "  <leader>jq   :SuperJson jq [filter]      Live jq Query Playground",
      "  <leader>jm   :SuperJson md               Convert Markdown tables -> JSON side-by-side",
      "  <leader>jM   :SuperJson md_live          Live auto-sync Markdown -> JSON preview",
      "  <leader>jf   :SuperJson format           Format / prettify JSON (preserves key order)",
      "  <leader>jF   :SuperJson minify           Minify JSON to single line",
      "  <leader>js   :SuperJson sort             Sort all JSON object keys recursively",
      "  <leader>jv   :SuperJson validate         Validate JSON syntax & local $schema",
      "  <leader>jV   :SuperJson schema           Validate against chosen JSON Schema file",
      "  <leader>jy   :SuperJson path             Yank JSONPath under cursor ($.a.b[0])",
      "  <leader>jY   :SuperJson jq_path          Yank jq path under cursor (.a.b[0])",
      "  <leader>jd   :SuperJson diff             Semantic key-sorted diff vs disk",
      "  <leader>jD   :SuperJson diff_clipboard   Semantic key-sorted diff vs clipboard",
      "  <leader>ji   :SuperJson inspect          Floating JSON Inspector HUD",
      "  <leader>jb   :SuperJson breadcrumb       Toggle live JSONPath winbar breadcrumb",
      "  <leader>jr   :SuperJson rainbow          Toggle rainbow colors (Table View & JSON Editor)",
      "  <leader>jz   :SuperJson zebra            Toggle alternating row backgrounds (Table & Editor)",
      "  <leader>j?   :SuperJson help [topic]     Open this Help & Examples reference",
      "               :SuperJsonReload            Hot-reload plugin Lua modules & commands",
    },
  },
}

local AUG = vim.api.nvim_create_augroup("SuperJsonHelpColors", { clear = true })

local function hl_fg(name, fallback)
  local ok, h = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
  return (ok and h and h.fg) or fallback
end

local function setup_highlights()
  local sec_colors = {
    hl_fg("DiagnosticInfo", 0x78a9ff),
    hl_fg("DiagnosticOk", 0x25be6a),
    hl_fg("DiagnosticWarn", 0xe0af68),
    hl_fg("DiagnosticError", 0xee5396),
    hl_fg("DiagnosticHint", 0x3ddbd9),
    hl_fg("Keyword", 0xbe95ff),
  }
  vim.api.nvim_set_hl(0, "SuperJsonHelpTabActive", { bg = hl_fg("DiagnosticInfo", 0x2563eb), fg = 0x0b0f19, bold = true })
  vim.api.nvim_set_hl(0, "SuperJsonHelpTab", { fg = hl_fg("Title", 0x7aa2f7), bold = true })
  vim.api.nvim_set_hl(0, "SuperJsonHelpTitle", { fg = hl_fg("Title", 0x8cb6ff), bold = true })
  vim.api.nvim_set_hl(0, "SuperJsonHelpSection", { fg = hl_fg("DiagnosticWarn", 0xe0af68), bold = true })
  for idx, fg in ipairs(sec_colors) do
    vim.api.nvim_set_hl(0, "SuperJsonHelpSection" .. idx, { fg = fg, bold = true })
  end
  vim.api.nvim_set_hl(0, "SuperJsonHelpKey", { fg = hl_fg("Identifier", 0x7dcfff), bold = true })
  vim.api.nvim_set_hl(0, "SuperJsonHelpSpecialKey", { fg = hl_fg("Constant", 0x5ae0df), bold = true })
  vim.api.nvim_set_hl(0, "SuperJsonHelpCmd", { fg = hl_fg("Keyword", 0xbe95ff), bold = true })
  vim.api.nvim_set_hl(0, "SuperJsonHelpNote", { fg = hl_fg("Comment", 0x7f889f), italic = true })
  vim.api.nvim_set_hl(0, "SuperJsonHelpExample", { fg = hl_fg("DiagnosticOk", 0x9ece6a) })
  vim.api.nvim_set_hl(0, "SuperJsonHelpMeta", { fg = hl_fg("FloatBorder", hl_fg("Comment", 0x6e6f70)) })
end

vim.api.nvim_create_autocmd("ColorScheme", {
  group = AUG,
  callback = setup_highlights,
})

---Open the contextual Help & Examples floating window.
---@param initial_topic? string "table"|"sql"|"autofilter"|"tree"|"jq"|"markdown"|"global"
function M.open(initial_topic)
  setup_highlights()

  local topic_idx = 1
  if initial_topic and TOPICS[initial_topic] then
    for idx, t in ipairs(TOPIC_ORDER) do
      if t == initial_topic then
        topic_idx = idx
        break
      end
    end
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "superjson-help"

  local w = math.min(96, math.floor(vim.o.columns * 0.88))
  local h = math.min(34, math.floor(vim.o.lines * 0.82))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = w,
    height = h,
    row = math.floor((vim.o.lines - h) / 2),
    col = math.floor((vim.o.columns - w) / 2),
    style = "minimal",
    border = "rounded",
    title = " 󰘦 SuperJson Help & Examples ",
    title_pos = "center",
    zindex = 200,
  })
  vim.wo[win].wrap = false
  vim.wo[win].cursorline = true

  local function render()
    local key = TOPIC_ORDER[topic_idx]
    local topic = TOPICS[key]

    local tab_parts = {}
    local tab_spans = {}
    local col_pos = 2
    for idx, t in ipairs(TOPIC_ORDER) do
      local label = (idx == topic_idx) and ("[" .. t .. "]") or (" " .. t .. " ")
      tab_parts[#tab_parts + 1] = label
      tab_spans[#tab_spans + 1] = { start = col_pos, finish = col_pos + #label, active = (idx == topic_idx) }
      col_pos = col_pos + #label + 1
    end

    local lines = {
      "  " .. table.concat(tab_parts, " "),
      "  " .. string.rep("─", w - 4),
      "  " .. topic.title .. "   │   <Tab>/<S-Tab> switch topic │ y copy examples │ q/?/<Esc> close",
      "  " .. string.rep("─", w - 4),
      "",
    }

    local hls = {
      { 1, 0, #lines[2], "SuperJsonHelpMeta" },
      { 2, 2, 2 + #topic.title, "SuperJsonHelpTitle" },
      { 2, 2 + #topic.title, #lines[3], "SuperJsonHelpMeta" },
      { 3, 0, #lines[4], "SuperJsonHelpMeta" },
    }
    for _, ts in ipairs(tab_spans) do
      hls[#hls + 1] = { 0, ts.start, ts.finish, ts.active and "SuperJsonHelpTabActive" or "SuperJsonHelpTab" }
    end

    local in_examples = false
    local sec_idx = 0
    for _, raw in ipairs(topic.lines) do
      local line = "  " .. raw
      local row = #lines
      lines[#lines + 1] = line
      if raw:match("^[A-Z][A-Z0-9 ,&/%-%(%)]+$") then
        sec_idx = (sec_idx % 6) + 1
        hls[#hls + 1] = { row, 2, #line, "SuperJsonHelpSection" .. sec_idx }
        in_examples = raw:find("EXAMPLE", 1, true) ~= nil
      elseif in_examples then
        hls[#hls + 1] = { row, 2, #line, "SuperJsonHelpExample" }
      else
        local key_end = line:find("  ", 4, true)
        if key_end then
          hls[#hls + 1] = { row, 2, key_end, "SuperJsonHelpKey" }
          local seg = line:sub(3, key_end)
          local p = 1
          while true do
            local s, e = seg:find("<[^>]+>", p)
            if not s then break end
            hls[#hls + 1] = { row, 2 + s - 1, 2 + e, "SuperJsonHelpSpecialKey" }
            p = e + 1
          end
          local c_s, c_e = line:find(":SuperJson[%w_%-]*", key_end)
          if c_s then
            hls[#hls + 1] = { row, c_s - 1, c_e, "SuperJsonHelpCmd" }
          end
          local np = key_end
          while true do
            local s, e = line:find("%b()", np)
            if not s then break end
            hls[#hls + 1] = { row, s - 1, e, "SuperJsonHelpNote" }
            np = e + 1
          end
        end
      end
    end

    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false

    vim.api.nvim_buf_clear_namespace(buf, NS, 0, -1)
    for _, hl in ipairs(hls) do
      pcall(vim.api.nvim_buf_add_highlight, buf, NS, hl[4], hl[1], hl[2], hl[3])
    end
    pcall(vim.api.nvim_win_set_cursor, win, { 5, 0 })
  end

  render()

  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end

  vim.keymap.set("n", "q", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "<Esc>", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "?", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "<Tab>", function()
    topic_idx = (topic_idx % #TOPIC_ORDER) + 1
    render()
  end, { buffer = buf, silent = true })
  vim.keymap.set("n", "<S-Tab>", function()
    topic_idx = ((topic_idx - 2) % #TOPIC_ORDER) + 1
    render()
  end, { buffer = buf, silent = true })
  vim.keymap.set("n", "l", function()
    topic_idx = (topic_idx % #TOPIC_ORDER) + 1
    render()
  end, { buffer = buf, silent = true })
  vim.keymap.set("n", "h", function()
    topic_idx = ((topic_idx - 2) % #TOPIC_ORDER) + 1
    render()
  end, { buffer = buf, silent = true })
  vim.keymap.set("n", "y", function()
    local topic = TOPICS[TOPIC_ORDER[topic_idx]]
    local text = table.concat(topic.lines, "\n")
    vim.fn.setreg("+", text)
    vim.fn.setreg('"', text)
    vim.notify("super-json: Copied '" .. topic.title .. "' help & examples to clipboard.", vim.log.levels.INFO)
  end, { buffer = buf, silent = true })

  return win
end

return M

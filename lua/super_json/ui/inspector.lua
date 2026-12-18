-- Floating JSON Inspector HUD with buffer stats, cursor path, and one-key actions.

local parser = require("super_json.core.parser")
local jsonpath = require("super_json.core.jsonpath")
local help_ui = require("super_json.ui.help")

local M = {}

function M.open(src_buf, actions)
  src_buf = src_buf or vim.api.nvim_get_current_buf()
  local src_win = vim.api.nvim_get_current_win()
  local cursor = vim.api.nvim_win_get_cursor(src_win)
  local src_lines = vim.api.nvim_buf_get_lines(src_buf, 0, -1, false)
  local src = table.concat(src_lines, "\n")
  local filename = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(src_buf), ":t")
  if filename == "" then
    filename = "[No Name]"
  end

  local ast, err = parser.parse(src)
  local lines = {
    "  󰘦  SuperJson Inspector — " .. filename,
    "  " .. string.rep("─", 54),
    "",
  }

  if err then
    lines[#lines + 1] = string.format("  Status    : ✗ Invalid JSON (L%d:%d)", err.line, err.col)
    lines[#lines + 1] = "  Error     : " .. err.message
    lines[#lines + 1] = string.format("  Size      : %d bytes  (%d lines)", #src, #src_lines)
  else
    local st = parser.stats(ast)
    local segs, node = jsonpath.path_at_position(ast, cursor[1], cursor[2] + 1)
    local jp = jsonpath.format_jsonpath(segs)
    local jqp = jsonpath.format_jq_path(segs)
    lines[#lines + 1] = "  Status    : ✓ Valid JSON"
    lines[#lines + 1] = string.format("  Size      : %d bytes  (%d lines)", #src, #src_lines)
    lines[#lines + 1] = string.format("  Root Type : %s   │   Max Depth : %d", ast.type, st.max_depth)
    lines[#lines + 1] = string.format("  Nodes     : %d  (objects: %d, arrays: %d, keys: %d)", st.nodes, st.objects, st.arrays, st.keys)
    lines[#lines + 1] = string.format("  Scalars   : strings: %d, numbers: %d, bools: %d, nulls: %d", st.strings, st.numbers, st.booleans, st.nulls)
    lines[#lines + 1] = ""
    lines[#lines + 1] = "  Cursor    : " .. jp
    lines[#lines + 1] = "  jq Path   : " .. jqp
    lines[#lines + 1] = "  Node Type : " .. (node and node.type or "unknown")
  end

  lines[#lines + 1] = ""
  lines[#lines + 1] = "  " .. string.rep("─", 54)
  lines[#lines + 1] = "  Quick Actions:"
  lines[#lines + 1] = "    [t] Tree Explorer      [q] jq Query Playground"
  lines[#lines + 1] = "    [f] Format JSON        [m] Minify JSON"
  lines[#lines + 1] = "    [s] Sort Keys          [v] Validate / Schema"
  lines[#lines + 1] = "    [y] Yank JSONPath      [d] Semantic Diff (Disk)"
  lines[#lines + 1] = "    [M] Markdown → JSON    [?] Help & Examples  [<Esc>] Close"
  lines[#lines + 1] = ""

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local w = 60
  local h = #lines
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = w,
    height = h,
    row = math.floor((vim.o.lines - h) / 2),
    col = math.floor((vim.o.columns - w) / 2),
    style = "minimal",
    border = "rounded",
    title = " 󰘦 SuperJson HUD ",
    title_pos = "center",
  })

  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end

  local function run(fn)
    close()
    if fn then
      vim.schedule(fn)
    end
  end

  vim.keymap.set("n", "<Esc>", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "x", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "?", function()
    help_ui.open("global")
  end, { buffer = buf, silent = true })

  if actions then
    vim.keymap.set("n", "t", function() run(actions.tree) end, { buffer = buf, silent = true })
    vim.keymap.set("n", "q", function() run(actions.jq) end, { buffer = buf, silent = true })
    vim.keymap.set("n", "f", function() run(actions.format) end, { buffer = buf, silent = true })
    vim.keymap.set("n", "m", function() run(actions.minify) end, { buffer = buf, silent = true })
    vim.keymap.set("n", "s", function() run(actions.sort_keys) end, { buffer = buf, silent = true })
    vim.keymap.set("n", "v", function() run(actions.validate) end, { buffer = buf, silent = true })
    vim.keymap.set("n", "y", function() run(actions.yank_path) end, { buffer = buf, silent = true })
    vim.keymap.set("n", "d", function() run(actions.diff_disk) end, { buffer = buf, silent = true })
    vim.keymap.set("n", "M", function() run(actions.md_live) end, { buffer = buf, silent = true })
  end

  return win
end

return M

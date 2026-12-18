-- Interactive collapsible JSON Tree Explorer (sidebar or floating window).

local config = require("super_json.config")
local parser = require("super_json.core.parser")
local jsonpath = require("super_json.core.jsonpath")
local help_ui = require("super_json.ui.help")

local M = {}

local NS = vim.api.nvim_create_namespace("super_json_tree")

local state = {
  tree_buf = nil,
  tree_win = nil,
  src_buf = nil,
  src_win = nil,
  ast = nil,
  expanded = {}, -- path_key -> boolean
  rows = {}, -- rendered row metadata
  filter = "",
}

local function setup_highlights()
  vim.api.nvim_set_hl(0, "SuperJsonTreeHeader", { link = "Title", default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTreeKey", { link = "Identifier", default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTreeIndex", { link = "Number", default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTreeString", { link = "String", default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTreeNumber", { link = "Number", default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTreeBool", { link = "Boolean", default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTreeNull", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTreeMeta", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "SuperJsonTreeIcon", { link = "Special", default = true })
end

local function is_valid_win(win)
  return win and vim.api.nvim_win_is_valid(win)
end

local function is_valid_buf(buf)
  return buf and vim.api.nvim_buf_is_valid(buf)
end

local function init_expansion(ast, max_depth)
  state.expanded = {}
  local function walk(node, segs, depth)
    local key = jsonpath.format_jsonpath(segs)
    if node.type == "object" or node.type == "array" then
      state.expanded[key] = depth < max_depth
      if node.type == "object" then
        for _, entry in ipairs(node.entries) do
          local child_segs = vim.list_extend(vim.deepcopy(segs), { entry.key })
          walk(entry.value, child_segs, depth + 1)
        end
      else
        for idx, item in ipairs(node.items) do
          local child_segs = vim.list_extend(vim.deepcopy(segs), { idx - 1 })
          walk(item, child_segs, depth + 1)
        end
      end
    end
  end
  walk(ast, {}, 0)
end

local function preview_value(node)
  if node.type == "string" then
    local s = node.value:gsub("\n", "\\n")
    if #s > 36 then
      s = s:sub(1, 33) .. "..."
    end
    return '"' .. s .. '"', "SuperJsonTreeString"
  elseif node.type == "number" then
    return node.raw or tostring(node.value), "SuperJsonTreeNumber"
  elseif node.type == "boolean" then
    return node.value and "true" or "false", "SuperJsonTreeBool"
  elseif node.type == "null" then
    return "null", "SuperJsonTreeNull"
  elseif node.type == "object" then
    return string.format("{ %d }", #node.entries), "SuperJsonTreeMeta"
  elseif node.type == "array" then
    return string.format("[ %d ]", #node.items), "SuperJsonTreeMeta"
  end
  return "", "Normal"
end

local function matches_filter(label, node, filter_lower)
  if filter_lower == "" then
    return true
  end
  if label:lower():find(filter_lower, 1, true) then
    return true
  end
  if node.type == "string" and node.value:lower():find(filter_lower, 1, true) then
    return true
  elseif (node.type == "number" or node.type == "boolean") and tostring(node.value):lower():find(filter_lower, 1, true) then
    return true
  end
  return false
end

local function render_tree()
  if not is_valid_buf(state.tree_buf) or not state.ast then
    return
  end

  setup_highlights()

  local lines = {}
  local hls = {}
  state.rows = {}

  local filter_lower = (state.filter or ""):lower()
  local header = "󰘦 JSON Tree"
  if state.filter ~= "" then
    header = header .. "  [filter: " .. state.filter .. "]"
  end
  lines[1] = header
  lines[2] = "  <CR> toggle │ o jump │ y/Y path │ / filter │ E/C all │ ? help │ q quit"
  lines[3] = string.rep("─", 56)
  hls[#hls + 1] = { 0, 0, #lines[1], "SuperJsonTreeHeader" }
  hls[#hls + 1] = { 1, 0, #lines[2], "SuperJsonTreeMeta" }
  hls[#hls + 1] = { 2, 0, #lines[3], "SuperJsonTreeMeta" }

  local function emit(label, is_index, node, segs, depth)
    local path_key = jsonpath.format_jsonpath(segs)
    local is_container = (node.type == "object" or node.type == "array")
    local expanded = state.expanded[path_key] == true

    -- When filtering, expand everything and only emit matching nodes/ancestors
    if filter_lower ~= "" then
      expanded = true
    end

    local indent = string.rep("  ", depth)
    local fold_icon = is_container and (expanded and "▾ " or "▸ ") or "  "
    local val_str, val_hl = preview_value(node)
    local sep = is_container and " " or ": "
    local line = indent .. fold_icon .. label .. sep .. val_str

    local row_idx = #lines -- 0-indexed line in buffer
    local include_self = matches_filter(label, node, filter_lower)

    local child_start_row = #lines + 1
    local any_child = false

    local saved_line_count = #lines
    local saved_hl_count = #hls
    local saved_row_count = #state.rows

    lines[#lines + 1] = line
    state.rows[row_idx + 1] = {
      node = node,
      segments = segs,
      path = path_key,
      jq_path = jsonpath.format_jq_path(segs),
      is_container = is_container,
    }

    local col_icon_end = #indent + #fold_icon
    local col_label_end = col_icon_end + #label
    local col_val_start = col_label_end + #sep
    hls[#hls + 1] = { row_idx, #indent, col_icon_end, "SuperJsonTreeIcon" }
    hls[#hls + 1] = { row_idx, col_icon_end, col_label_end, is_index and "SuperJsonTreeIndex" or "SuperJsonTreeKey" }
    hls[#hls + 1] = { row_idx, col_val_start, #line, val_hl }

    if is_container and expanded then
      if node.type == "object" then
        for _, entry in ipairs(node.entries) do
          local child_segs = vim.list_extend(vim.deepcopy(segs), { entry.key })
          if emit(entry.key, false, entry.value, child_segs, depth + 1) then
            any_child = true
          end
        end
      else
        for idx, item in ipairs(node.items) do
          local child_segs = vim.list_extend(vim.deepcopy(segs), { idx - 1 })
          if emit("[" .. tostring(idx - 1) .. "]", true, item, child_segs, depth + 1) then
            any_child = true
          end
        end
      end
    end

    if filter_lower ~= "" and not include_self and not any_child then
      -- Roll back this branch
      while #lines > saved_line_count do
        lines[#lines] = nil
      end
      while #hls > saved_hl_count do
        hls[#hls] = nil
      end
      for k = saved_row_count + 1, child_start_row + 50 do
        if state.rows[k] then
          state.rows[k] = nil
        end
      end
      return false
    end
    return true
  end

  emit("$", false, state.ast, {}, 0)

  vim.bo[state.tree_buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.tree_buf, 0, -1, false, lines)
  vim.bo[state.tree_buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(state.tree_buf, NS, 0, -1)
  for _, h in ipairs(hls) do
    pcall(vim.api.nvim_buf_add_highlight, state.tree_buf, NS, h[4], h[1], h[2], h[3])
  end
end

local function current_row()
  if not is_valid_win(state.tree_win) then
    return nil
  end
  local lnum = vim.api.nvim_win_get_cursor(state.tree_win)[1]
  return state.rows[lnum]
end

local function jump_to_source(focus_source)
  local row = current_row()
  if not row or not row.node then
    return
  end
  if is_valid_win(state.src_win) and is_valid_buf(state.src_buf) then
    local line = math.max(1, row.node.start_line or 1)
    local col = math.max(0, (row.node.start_col or 1) - 1)
    pcall(vim.api.nvim_win_set_cursor, state.src_win, { line, col })
    vim.api.nvim_win_call(state.src_win, function()
      vim.cmd("normal! zz")
    end)
    if focus_source then
      vim.api.nvim_set_current_win(state.src_win)
    end
  end
end

local function set_all_expanded(flag)
  for k in pairs(state.expanded) do
    state.expanded[k] = flag
  end
  render_tree()
end

function M.refresh()
  if not is_valid_buf(state.src_buf) then
    return false
  end
  local src = table.concat(vim.api.nvim_buf_get_lines(state.src_buf, 0, -1, false), "\n")
  local ast, err = parser.parse(src)
  if err then
    vim.notify(string.format("super-json: Parse error at L%d:%d: %s", err.line, err.col, err.message), vim.log.levels.ERROR)
    return false
  end
  state.ast = ast
  render_tree()
  return true
end

function M.close()
  if is_valid_win(state.tree_win) then
    pcall(vim.api.nvim_win_close, state.tree_win, true)
  end
  state.tree_win = nil
  state.tree_buf = nil
end

function M.open(src_buf)
  src_buf = src_buf or vim.api.nvim_get_current_buf()
  local src_win = vim.api.nvim_get_current_win()
  local src = table.concat(vim.api.nvim_buf_get_lines(src_buf, 0, -1, false), "\n")
  local ast, err = parser.parse(src)
  if err then
    vim.notify(string.format("super-json: JSON parse error at L%d:%d: %s", err.line, err.col, err.message), vim.log.levels.ERROR)
    return false
  end

  state.src_buf = src_buf
  state.src_win = src_win
  state.ast = ast
  state.filter = ""
  init_expansion(ast, config.options.tree.expand_depth or 2)

  if not is_valid_buf(state.tree_buf) then
    state.tree_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[state.tree_buf].buftype = "nofile"
    vim.bo[state.tree_buf].bufhidden = "wipe"
    vim.bo[state.tree_buf].swapfile = false
    vim.bo[state.tree_buf].filetype = "superjson-tree"
    pcall(vim.api.nvim_buf_set_name, state.tree_buf, "super-json://tree")
  end

  if not is_valid_win(state.tree_win) then
    local pos = config.options.tree.position or "right"
    local width = config.options.tree.width or 44
    if pos == "float" then
      local w = math.min(math.floor(vim.o.columns * 0.65), 80)
      local h = math.min(math.floor(vim.o.lines * 0.75), 36)
      state.tree_win = vim.api.nvim_open_win(state.tree_buf, true, {
        relative = "editor",
        width = w,
        height = h,
        row = math.floor((vim.o.lines - h) / 2),
        col = math.floor((vim.o.columns - w) / 2),
        style = "minimal",
        border = "rounded",
        title = " 󰘦 SuperJson Tree ",
        title_pos = "center",
      })
    else
      local cmd = (pos == "left") and "topleft vsplit" or "botright vsplit"
      vim.cmd(cmd)
      state.tree_win = vim.api.nvim_get_current_win()
      vim.api.nvim_win_set_buf(state.tree_win, state.tree_buf)
      vim.api.nvim_win_set_width(state.tree_win, width)
    end
    vim.wo[state.tree_win].number = false
    vim.wo[state.tree_win].relativenumber = false
    vim.wo[state.tree_win].signcolumn = "no"
    vim.wo[state.tree_win].wrap = false
    vim.wo[state.tree_win].cursorline = true
  else
    vim.api.nvim_set_current_win(state.tree_win)
  end

  render_tree()
  pcall(vim.api.nvim_win_set_cursor, state.tree_win, { 4, 0 })

  local buf = state.tree_buf
  local map = function(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, silent = true, desc = desc })
  end

  map("<CR>", function()
    local row = current_row()
    if not row then
      return
    end
    if row.is_container then
      state.expanded[row.path] = not state.expanded[row.path]
      render_tree()
    else
      jump_to_source(false)
    end
  end, "Toggle node or jump")

  map("l", function()
    local row = current_row()
    if row and row.is_container then
      state.expanded[row.path] = true
      render_tree()
    end
  end, "Expand node")

  map("h", function()
    local row = current_row()
    if row and row.is_container then
      state.expanded[row.path] = false
      render_tree()
    end
  end, "Collapse node")

  map("o", function()
    jump_to_source(true)
  end, "Jump to source line and focus")

  map("g", function()
    jump_to_source(false)
  end, "Preview source line")

  map("E", function()
    set_all_expanded(true)
  end, "Expand all nodes")

  map("C", function()
    set_all_expanded(false)
    state.expanded["$"] = true
    render_tree()
  end, "Collapse all nodes")

  map("y", function()
    local row = current_row()
    if row then
      vim.fn.setreg("+", row.path)
      vim.fn.setreg('"', row.path)
      vim.notify("Copied JSONPath: " .. row.path, vim.log.levels.INFO)
    end
  end, "Yank JSONPath")

  map("Y", function()
    local row = current_row()
    if row then
      vim.fn.setreg("+", row.jq_path)
      vim.fn.setreg('"', row.jq_path)
      vim.notify("Copied jq path: " .. row.jq_path, vim.log.levels.INFO)
    end
  end, "Yank jq path")

  map("/", function()
    vim.ui.input({ prompt = "Filter JSON tree (empty to clear): ", default = state.filter }, function(input)
      if input ~= nil then
        state.filter = input
        render_tree()
      end
    end)
  end, "Filter tree")

  map("r", function()
    M.refresh()
  end, "Refresh tree")

  map("?", function()
    help_ui.open("tree")
  end, "Show Help & Examples")

  map("q", M.close, "Close tree")
  map("<Esc>", M.close, "Close tree")

  return true
end

function M.toggle(src_buf)
  if is_valid_win(state.tree_win) then
    M.close()
    return false
  end
  return M.open(src_buf)
end

return M

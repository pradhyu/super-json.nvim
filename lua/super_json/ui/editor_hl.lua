-- Rainbow nesting/field colors and alternating zebra row shading for JSON/JSONC/JSONL edit buffers.
-- Powered by Neovim's ephemeral decoration provider so only visible viewport lines are decorated.

local config = require("super_json.config")

local M = {}

local NS = vim.api.nvim_create_namespace("super_json_editor_hl")
local AUG = vim.api.nvim_create_augroup("SuperJsonEditorHl", { clear = true })

local DEFAULT_RAINBOW_DARK = {
  "#7aa2f7", -- sky blue
  "#9ece6a", -- emerald green
  "#e0af68", -- amber gold
  "#bb9af7", -- lavender purple
  "#2ac3de", -- cyan teal
  "#f7768e", -- coral rose
  "#ff9e64", -- tangerine orange
  "#73daca", -- mint aqua
}

local DEFAULT_RAINBOW_LIGHT = {
  "#1d4ed8", -- royal blue
  "#15803d", -- forest green
  "#b45309", -- warm amber
  "#7e22ce", -- deep violet
  "#0e7490", -- deep cyan
  "#be123c", -- crimson
  "#c2410c", -- burnt orange
  "#0f766e", -- teal
}

local provider_registered = false
local buf_overrides = {} -- bufnr -> { rainbow?: boolean, zebra_rows?: boolean }
local depth_cache = {} -- bufnr -> { tick = number, depths = number[] }
local win_state = {} -- transient per-redraw state shared between on_win and on_line

local MAX_EXACT_DEPTH_LINES = 20000

local function color_slot(idx, palette_len)
  local n = math.max(1, palette_len or 8)
  return ((math.max(1, idx) - 1) % n) + 1
end

function M.get_rainbow_palette()
  local ed = config.options.editor or {}
  local an = config.options.analytics or {}
  local custom = ed.rainbow_palette or an.rainbow_palette
  if type(custom) == "table" and #custom > 0 then
    return custom, true
  end
  if vim.o.background == "light" then
    return DEFAULT_RAINBOW_LIGHT, false
  end
  return DEFAULT_RAINBOW_DARK, false
end

function M.setup_highlights()
  local is_light = vim.o.background == "light"
  vim.api.nvim_set_hl(0, "SuperJsonEditRowAlt", {
    bg = is_light and "#edf2f7" or "#1f2436",
    default = true,
  })

  local palette, is_custom = M.get_rainbow_palette()
  for idx, color in ipairs(palette) do
    local spec = { fg = color }
    if not is_custom then
      spec.default = true
    end
    vim.api.nvim_set_hl(0, "SuperJsonEditRainbow" .. idx, spec)
  end
end

function M.is_json_buffer(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  local bt = vim.bo[bufnr].buftype
  if bt ~= "" and bt ~= "acwrite" then
    return false
  end
  local ft = vim.bo[bufnr].filetype or ""
  if ft == "json" or ft == "jsonc" or ft == "jsonl" or ft == "ndjson" then
    return true
  end
  local name = (vim.api.nvim_buf_get_name(bufnr) or ""):lower()
  if name:match("%.json$") or name:match("%.jsonc$") or name:match("%.jsonl$") or name:match("%.ndjson$") then
    return true
  end
  return false
end

function M.get_state(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local ed = config.options.editor or {}
  local ov = buf_overrides[bufnr] or {}
  local rainbow = ov.rainbow
  if rainbow == nil then
    rainbow = (ed.rainbow == true)
  end
  local zebra_rows = ov.zebra_rows
  if zebra_rows == nil then
    zebra_rows = (ed.zebra_rows ~= false)
  end
  return {
    rainbow = rainbow,
    zebra_rows = zebra_rows,
  }
end

local function redraw_buf(bufnr)
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    pcall(vim.cmd, "redraw")
  end
end

function M.set_rainbow(bufnr, enabled)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  buf_overrides[bufnr] = buf_overrides[bufnr] or {}
  buf_overrides[bufnr].rainbow = enabled == true
  M.setup_highlights()
  redraw_buf(bufnr)
  return buf_overrides[bufnr].rainbow
end

function M.toggle_rainbow(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local st = M.get_state(bufnr)
  local next_val = not st.rainbow
  M.set_rainbow(bufnr, next_val)
  vim.notify("super-json: JSON editor rainbow colors " .. (next_val and "ON" or "OFF"), vim.log.levels.INFO)
  return next_val
end

function M.set_zebra_rows(bufnr, enabled)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  buf_overrides[bufnr] = buf_overrides[bufnr] or {}
  buf_overrides[bufnr].zebra_rows = enabled == true
  M.setup_highlights()
  redraw_buf(bufnr)
  return buf_overrides[bufnr].zebra_rows
end

function M.toggle_zebra_rows(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local st = M.get_state(bufnr)
  local next_val = not st.zebra_rows
  M.set_zebra_rows(bufnr, next_val)
  vim.notify("super-json: JSON editor alternating row shading " .. (next_val and "ON" or "OFF"), vim.log.levels.INFO)
  return next_val
end

--- Scan a single JSON/JSONC line and produce rainbow highlight spans + ending bracket depth.
--- - On JSONL / compact single-line objects with >= 2 top-level `"key":` pairs on the line,
---   each `"key": value` field gets its own distinct column rainbow color.
--- - On standard pretty-printed JSON lines, brackets `{ } [ ]` and object `"keys"` are
---   colored by nesting depth.
--- @param line string
--- @param start_depth number
--- @param palette_len number
--- @return table[] spans { { start_col_0, end_col_0, hl_group }, ... }
--- @return number end_depth
function M.compute_line_highlights(line, start_depth, palette_len)
  local spans = {}
  local len = #line
  local depth = math.max(0, start_depth or 0)
  if len == 0 then
    return spans, depth
  end

  local i = 1
  local in_str = false
  local escaped = false
  local str_start = nil

  -- Collect tokens for both compact-object detection and depth-based highlighting
  local brackets = {} -- { col0, depth }
  local keys = {} -- { s0, e0, depth, colon_pos }
  local commas = {} -- { col0, depth }
  local min_key_depth = nil

  while i <= len do
    local b = line:byte(i)
    if in_str then
      if escaped then
        escaped = false
      elseif b == 92 then -- '\'
        escaped = true
      elseif b == 34 then -- '"'
        in_str = false
        local str_end = i
        -- Peek ahead past whitespace for ':' to classify object keys
        local j = i + 1
        while j <= len do
          local nb = line:byte(j)
          if nb == 32 or nb == 9 then
            j = j + 1
          else
            break
          end
        end
        if j <= len and line:byte(j) == 58 then -- ':'
          local kd = math.max(1, depth)
          keys[#keys + 1] = { s0 = str_start - 1, e0 = str_end, depth = kd, colon_pos = j }
          if not min_key_depth or kd < min_key_depth then
            min_key_depth = kd
          end
        end
        str_start = nil
      end
    else
      if b == 34 then -- '"'
        in_str = true
        escaped = false
        str_start = i
      elseif b == 47 and i < len and line:byte(i + 1) == 47 then -- '//' JSONC comment
        break
      elseif b == 123 or b == 91 then -- '{' or '['
        depth = depth + 1
        brackets[#brackets + 1] = { col0 = i - 1, depth = depth, is_close = false }
      elseif b == 125 or b == 93 then -- '}' or ']'
        local d = math.max(1, depth)
        brackets[#brackets + 1] = { col0 = i - 1, depth = d, is_close = true }
        depth = math.max(0, depth - 1)
      elseif b == 44 then -- ','
        commas[#commas + 1] = { col0 = i - 1, depth = math.max(1, depth) }
      end
    end
    i = i + 1
  end

  -- Check if this line is a JSONL / compact object with >= 2 keys at its primary depth
  local top_keys = {}
  if min_key_depth then
    for _, k in ipairs(keys) do
      if k.depth == min_key_depth then
        top_keys[#top_keys + 1] = k
      end
    end
  end

  if #top_keys >= 2 then
    -- Rainbow column mode for compact/JSONL records: each field `"key": value` gets a distinct color
    for idx, k in ipairs(top_keys) do
      local next_k = top_keys[idx + 1]
      local field_end = len
      if next_k then
        -- Trim back before the comma separating this field from the next key
        local limit = next_k.s0
        for c_i = #commas, 1, -1 do
          local cm = commas[c_i]
          if cm.depth == min_key_depth and cm.col0 < limit and cm.col0 >= k.colon_pos then
            limit = cm.col0
            break
          end
        end
        field_end = limit
      else
        -- Stop before trailing closing '}' at the same depth
        for b_i = #brackets, 1, -1 do
          local br = brackets[b_i]
          if br.is_close and br.depth == min_key_depth and br.col0 >= k.colon_pos then
            field_end = br.col0
            break
          end
        end
      end
      if field_end > k.s0 then
        local slot = color_slot(idx, palette_len)
        spans[#spans + 1] = { k.s0, field_end, "SuperJsonEditRainbow" .. slot }
      end
    end
    -- Also color outer braces/brackets
    for _, br in ipairs(brackets) do
      if br.depth <= min_key_depth then
        local slot = color_slot(br.depth, palette_len)
        spans[#spans + 1] = { br.col0, br.col0 + 1, "SuperJsonEditRainbow" .. slot }
      end
    end
    return spans, depth
  end

  -- Standard pretty-printed JSON: color brackets and object keys by nesting depth
  for _, br in ipairs(brackets) do
    local slot = color_slot(br.depth, palette_len)
    spans[#spans + 1] = { br.col0, br.col0 + 1, "SuperJsonEditRainbow" .. slot }
  end
  for _, k in ipairs(keys) do
    local slot = color_slot(k.depth, palette_len)
    spans[#spans + 1] = { k.s0, k.e0, "SuperJsonEditRainbow" .. slot }
  end

  return spans, depth
end

--- Compute cached line-start bracket depths for a buffer (returns nil for huge >20k-line files)
local function get_line_depths(bufnr)
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  if line_count > MAX_EXACT_DEPTH_LINES then
    return nil
  end
  local tick = vim.api.nvim_buf_get_changedtick(bufnr)
  local cached = depth_cache[bufnr]
  if cached and cached.tick == tick then
    return cached.depths
  end

  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local depths = {}
  local depth = 0
  for r = 1, #lines do
    depths[r] = depth
    local line = lines[r]
    local in_str = false
    local esc = false
    local len = #line
    for i = 1, len do
      local b = line:byte(i)
      if in_str then
        if esc then
          esc = false
        elseif b == 92 then
          esc = true
        elseif b == 34 then
          in_str = false
        end
      else
        if b == 34 then
          in_str = true
        elseif b == 47 and i < len and line:byte(i + 1) == 47 then
          break
        elseif b == 123 or b == 91 then
          depth = depth + 1
        elseif b == 125 or b == 93 then
          depth = math.max(0, depth - 1)
        end
      end
    end
  end
  depth_cache[bufnr] = { tick = tick, depths = depths }
  return depths
end

local function approx_depth_from_indent(line, bufnr)
  local indent = #(line:match("^(%s*)") or "")
  local sw = vim.bo[bufnr].shiftwidth
  if not sw or sw <= 0 then
    sw = (config.options and config.options.indent) or 2
  end
  return math.floor(indent / math.max(1, sw))
end

function M.attach()
  M.setup_highlights()

  vim.api.nvim_create_autocmd("ColorScheme", {
    group = AUG,
    callback = M.setup_highlights,
  })

  vim.api.nvim_create_autocmd("BufWipeout", {
    group = AUG,
    callback = function(ev)
      buf_overrides[ev.buf] = nil
      depth_cache[ev.buf] = nil
    end,
  })

  if provider_registered then
    return
  end
  provider_registered = true

  vim.api.nvim_set_decoration_provider(NS, {
    on_win = function(_, win, buf, _, _)
      if not M.is_json_buffer(buf) then
        win_state[win] = nil
        return false
      end
      local st = M.get_state(buf)
      if not st.rainbow and not st.zebra_rows then
        win_state[win] = nil
        return false
      end
      local palette = M.get_rainbow_palette()
      win_state[win] = {
        buf = buf,
        rainbow = st.rainbow,
        zebra_rows = st.zebra_rows,
        palette_len = math.max(1, #palette),
        depths = st.rainbow and get_line_depths(buf) or nil,
      }
      return true
    end,
    on_line = function(_, win, buf, row)
      local ws = win_state[win]
      if not ws or ws.buf ~= buf then
        return
      end

      if ws.zebra_rows and (row % 2 == 1) then
        pcall(vim.api.nvim_buf_set_extmark, buf, NS, row, 0, {
          line_hl_group = "SuperJsonEditRowAlt",
          priority = 20,
          ephemeral = true,
        })
      end

      if ws.rainbow then
        local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
        if line and line ~= "" then
          local start_depth = (ws.depths and ws.depths[row + 1]) or approx_depth_from_indent(line, buf)
          local spans = M.compute_line_highlights(line, start_depth, ws.palette_len)
          for _, sp in ipairs(spans) do
            pcall(vim.api.nvim_buf_set_extmark, buf, NS, row, sp[1], {
              end_col = sp[2],
              hl_group = sp[3],
              priority = 120,
              ephemeral = true,
            })
          end
        end
      end
    end,
  })
end

function M.clear_overrides()
  buf_overrides = {}
  depth_cache = {}
end

return M

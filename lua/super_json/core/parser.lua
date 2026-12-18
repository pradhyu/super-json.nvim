-- Pure-Lua recursive-descent JSON parser preserving exact key order and line/col spans.
-- Produces an AST usable for JSONPath cursor resolution, Tree Explorer, schema diagnostics,
-- and deterministic serialization.

local M = {}

local NULL_SENTINEL = setmetatable({}, {
  __tostring = function()
    return "null"
  end,
})
M.NULL = NULL_SENTINEL

local function build_line_offsets(src)
  local offsets = { 1 }
  local pos = 1
  while true do
    local nl = src:find("\n", pos, true)
    if not nl then
      break
    end
    offsets[#offsets + 1] = nl + 1
    pos = nl + 1
  end
  return offsets
end

local function offset_to_pos(offsets, idx)
  local lo, hi = 1, #offsets
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    if offsets[mid] <= idx then
      lo = mid + 1
    else
      hi = mid - 1
    end
  end
  local line = math.max(1, hi)
  local col = idx - offsets[line] + 1
  return line, col
end

local function encode_utf8(cp)
  if cp <= 0x7F then
    return string.char(cp)
  elseif cp <= 0x7FF then
    return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + (cp % 0x40))
  elseif cp <= 0xFFFF then
    return string.char(
      0xE0 + math.floor(cp / 0x1000),
      0x80 + (math.floor(cp / 0x40) % 0x40),
      0x80 + (cp % 0x40)
    )
  else
    return string.char(
      0xF0 + math.floor(cp / 0x40000),
      0x80 + (math.floor(cp / 0x1000) % 0x40),
      0x80 + (math.floor(cp / 0x40) % 0x40),
      0x80 + (cp % 0x40)
    )
  end
end

---Parse a JSON string into an AST with exact source spans and preserved key order.
---@param src string
---@return table|nil ast
---@return table|nil err { message, line, col, offset }
function M.parse(src)
  if type(src) ~= "string" then
    return nil, { message = "Input must be a string", line = 1, col = 1, offset = 1 }
  end

  local len = #src
  local i = 1
  local offsets = build_line_offsets(src)

  local function fail(msg, at)
    local pos = math.min(at or i, math.max(len, 1))
    local line, col = offset_to_pos(offsets, pos)
    return nil, { message = msg, line = line, col = col, offset = pos }
  end

  local function skip_ws()
    while i <= len do
      local b = src:byte(i)
      if b == 32 or b == 9 or b == 10 or b == 13 then
        i = i + 1
      else
        break
      end
    end
  end

  local parse_value

  local function parse_string()
    local start_i = i
    if src:byte(i) ~= 34 then -- '"'
      return fail("Expected '\"'")
    end
    i = i + 1
    local out = {}
    while i <= len do
      local b = src:byte(i)
      if b == 34 then -- '"'
        local end_i = i
        i = i + 1
        local sl, sc = offset_to_pos(offsets, start_i)
        local el, ec = offset_to_pos(offsets, end_i)
        return {
          type = "string",
          value = table.concat(out),
          start_offset = start_i,
          end_offset = end_i,
          start_line = sl,
          start_col = sc,
          end_line = el,
          end_col = ec,
        }
      elseif b == 92 then -- '\'
        i = i + 1
        if i > len then
          return fail("Unterminated escape sequence", start_i)
        end
        local esc = src:byte(i)
        if esc == 34 then
          out[#out + 1] = '"'
        elseif esc == 92 then
          out[#out + 1] = "\\"
        elseif esc == 47 then
          out[#out + 1] = "/"
        elseif esc == 98 then
          out[#out + 1] = "\b"
        elseif esc == 102 then
          out[#out + 1] = "\f"
        elseif esc == 110 then
          out[#out + 1] = "\n"
        elseif esc == 114 then
          out[#out + 1] = "\r"
        elseif esc == 116 then
          out[#out + 1] = "\t"
        elseif esc == 117 then -- 'u'
          local hex = src:sub(i + 1, i + 4)
          if not hex:match("^[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]$") then
            return fail("Invalid unicode escape \\u" .. hex, i)
          end
          local cp = tonumber(hex, 16)
          i = i + 4
          if cp >= 0xD800 and cp <= 0xDBFF and src:sub(i + 1, i + 2) == "\\u" then
            local hex2 = src:sub(i + 3, i + 6)
            local cp2 = tonumber(hex2, 16)
            if cp2 and cp2 >= 0xDC00 and cp2 <= 0xDFFF then
              cp = 0x10000 + ((cp - 0xD800) * 0x400) + (cp2 - 0xDC00)
              i = i + 6
            end
          end
          out[#out + 1] = encode_utf8(cp)
        else
          return fail("Invalid escape character '\\" .. string.char(esc) .. "'", i)
        end
        i = i + 1
      elseif b < 0x20 then
        return fail("Unescaped control character in string", i)
      else
        local next_special = src:find('["\\%z\001-\031]', i)
        if not next_special then
          return fail("Unterminated string", start_i)
        end
        if next_special > i then
          out[#out + 1] = src:sub(i, next_special - 1)
          i = next_special
        end
      end
    end
    return fail("Unterminated string", start_i)
  end

  local function parse_number()
    local start_i = i
    local s, e = src:find("^-?%d+%.?%d*[eE]?[+-]?%d*", i)
    if not s then
      return fail("Invalid number")
    end
    local raw = src:sub(s, e)
    -- Strict JSON number check
    local ok = raw:match("^-?0$")
      or raw:match("^-?[1-9]%d*$")
      or raw:match("^-?0%.%d+$")
      or raw:match("^-?[1-9]%d*%.%d+$")
      or raw:match("^-?0[eE][+-]?%d+$")
      or raw:match("^-?[1-9]%d*[eE][+-]?%d+$")
      or raw:match("^-?0%.%d+[eE][+-]?%d+$")
      or raw:match("^-?[1-9]%d*%.%d+[eE][+-]?%d+$")
    if not ok then
      return fail("Malformed JSON number '" .. raw .. "'", start_i)
    end
    local num = tonumber(raw)
    if not num then
      return fail("Invalid number '" .. raw .. "'", start_i)
    end
    i = e + 1
    local sl, sc = offset_to_pos(offsets, start_i)
    local el, ec = offset_to_pos(offsets, e)
    return {
      type = "number",
      value = num,
      raw = raw,
      start_offset = start_i,
      end_offset = e,
      start_line = sl,
      start_col = sc,
      end_line = el,
      end_col = ec,
    }
  end

  local function parse_object()
    local start_i = i
    i = i + 1 -- skip '{'
    skip_ws()
    local entries = {}
    local map = {}
    if i <= len and src:byte(i) == 125 then -- '}'
      local end_i = i
      i = i + 1
      local sl, sc = offset_to_pos(offsets, start_i)
      local el, ec = offset_to_pos(offsets, end_i)
      return {
        type = "object",
        entries = entries,
        map = map,
        start_offset = start_i,
        end_offset = end_i,
        start_line = sl,
        start_col = sc,
        end_line = el,
        end_col = ec,
      }
    end

    while i <= len do
      skip_ws()
      if i > len or src:byte(i) ~= 34 then
        return fail("Expected string key in object")
      end
      local key_node, kerr = parse_string()
      if kerr then
        return nil, kerr
      end
      skip_ws()
      if i > len or src:byte(i) ~= 58 then -- ':'
        return fail("Expected ':' after object key '" .. key_node.value .. "'")
      end
      i = i + 1
      skip_ws()
      local val_node, verr = parse_value()
      if verr then
        return nil, verr
      end
      local entry = {
        key = key_node.value,
        key_node = key_node,
        value = val_node,
      }
      entries[#entries + 1] = entry
      map[key_node.value] = val_node

      skip_ws()
      if i > len then
        return fail("Unterminated object (missing '}')", start_i)
      end
      local b = src:byte(i)
      if b == 44 then -- ','
        i = i + 1
      elseif b == 125 then -- '}'
        local end_i = i
        i = i + 1
        local sl, sc = offset_to_pos(offsets, start_i)
        local el, ec = offset_to_pos(offsets, end_i)
        return {
          type = "object",
          entries = entries,
          map = map,
          start_offset = start_i,
          end_offset = end_i,
          start_line = sl,
          start_col = sc,
          end_line = el,
          end_col = ec,
        }
      else
        return fail("Expected ',' or '}' in object")
      end
    end
    return fail("Unterminated object", start_i)
  end

  local function parse_array()
    local start_i = i
    i = i + 1 -- skip '['
    skip_ws()
    local items = {}
    if i <= len and src:byte(i) == 93 then -- ']'
      local end_i = i
      i = i + 1
      local sl, sc = offset_to_pos(offsets, start_i)
      local el, ec = offset_to_pos(offsets, end_i)
      return {
        type = "array",
        items = items,
        start_offset = start_i,
        end_offset = end_i,
        start_line = sl,
        start_col = sc,
        end_line = el,
        end_col = ec,
      }
    end

    while i <= len do
      skip_ws()
      local item_node, ierr = parse_value()
      if ierr then
        return nil, ierr
      end
      items[#items + 1] = item_node
      skip_ws()
      if i > len then
        return fail("Unterminated array (missing ']')", start_i)
      end
      local b = src:byte(i)
      if b == 44 then -- ','
        i = i + 1
      elseif b == 93 then -- ']'
        local end_i = i
        i = i + 1
        local sl, sc = offset_to_pos(offsets, start_i)
        local el, ec = offset_to_pos(offsets, end_i)
        return {
          type = "array",
          items = items,
          start_offset = start_i,
          end_offset = end_i,
          start_line = sl,
          start_col = sc,
          end_line = el,
          end_col = ec,
        }
      else
        return fail("Expected ',' or ']' in array")
      end
    end
    return fail("Unterminated array", start_i)
  end

  parse_value = function()
    skip_ws()
    if i > len then
      return fail("Unexpected end of JSON input")
    end
    local b = src:byte(i)
    if b == 123 then
      return parse_object()
    elseif b == 91 then
      return parse_array()
    elseif b == 34 then
      return parse_string()
    elseif b == 45 or (b >= 48 and b <= 57) then
      return parse_number()
    elseif src:sub(i, i + 3) == "true" then
      local s, e = i, i + 3
      i = i + 4
      local sl, sc = offset_to_pos(offsets, s)
      local el, ec = offset_to_pos(offsets, e)
      return {
        type = "boolean",
        value = true,
        start_offset = s,
        end_offset = e,
        start_line = sl,
        start_col = sc,
        end_line = el,
        end_col = ec,
      }
    elseif src:sub(i, i + 4) == "false" then
      local s, e = i, i + 4
      i = i + 5
      local sl, sc = offset_to_pos(offsets, s)
      local el, ec = offset_to_pos(offsets, e)
      return {
        type = "boolean",
        value = false,
        start_offset = s,
        end_offset = e,
        start_line = sl,
        start_col = sc,
        end_line = el,
        end_col = ec,
      }
    elseif src:sub(i, i + 3) == "null" then
      local s, e = i, i + 3
      i = i + 4
      local sl, sc = offset_to_pos(offsets, s)
      local el, ec = offset_to_pos(offsets, e)
      return {
        type = "null",
        value = NULL_SENTINEL,
        start_offset = s,
        end_offset = e,
        start_line = sl,
        start_col = sc,
        end_line = el,
        end_col = ec,
      }
    else
      return fail("Unexpected token '" .. src:sub(i, i) .. "'")
    end
  end

  local ast, err = parse_value()
  if err then
    return nil, err
  end
  skip_ws()
  if i <= len then
    return fail("Unexpected trailing character '" .. src:sub(i, i) .. "'")
  end
  return ast, nil
end

---Convert AST node back into a plain Lua value (using vim.NIL for null).
function M.ast_to_lua(node)
  if not node then
    return nil
  end
  if node.type == "null" then
    return vim.NIL
  elseif node.type == "string" or node.type == "number" or node.type == "boolean" then
    return node.value
  elseif node.type == "array" then
    local out = {}
    for idx, item in ipairs(node.items) do
      out[idx] = M.ast_to_lua(item)
    end
    return out
  elseif node.type == "object" then
    local out = {}
    for _, entry in ipairs(node.entries) do
      out[entry.key] = M.ast_to_lua(entry.value)
    end
    return out
  end
  return nil
end

---Collect structural statistics for a parsed AST.
function M.stats(ast)
  local st = {
    nodes = 0,
    objects = 0,
    arrays = 0,
    strings = 0,
    numbers = 0,
    booleans = 0,
    nulls = 0,
    max_depth = 0,
    keys = 0,
  }

  local function walk(node, depth)
    if not node then
      return
    end
    st.nodes = st.nodes + 1
    if depth > st.max_depth then
      st.max_depth = depth
    end
    if node.type == "object" then
      st.objects = st.objects + 1
      st.keys = st.keys + #node.entries
      for _, entry in ipairs(node.entries) do
        walk(entry.value, depth + 1)
      end
    elseif node.type == "array" then
      st.arrays = st.arrays + 1
      for _, item in ipairs(node.items) do
        walk(item, depth + 1)
      end
    elseif node.type == "string" then
      st.strings = st.strings + 1
    elseif node.type == "number" then
      st.numbers = st.numbers + 1
    elseif node.type == "boolean" then
      st.booleans = st.booleans + 1
    elseif node.type == "null" then
      st.nulls = st.nulls + 1
    end
  end

  walk(ast, 1)
  return st
end

return M

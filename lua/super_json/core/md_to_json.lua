-- Markdown-to-JSON conversion engine (compatible with pradhyu/markdown-json).
-- Supports:
--   * YAML frontmatter global defaults + JSON Schema extraction
--   * camelCase table naming from preceding Markdown headings (fallback: table1, table2, ...)
--   * Dot-notation hierarchical object expansion (e.g. user.contact.email)
--   * Array column notation with [] (e.g. diagnosisCodes[] repeated across columns)
--   * Automatic type inference (null, boolean, number, inline JSON literals, string)
--   * ```test fenced code block extraction & per-block conversion

local parser = require("super_json.core.parser")
local formatter = require("super_json.core.formatter")
local schema_mod = require("super_json.core.schema")

local M = {}

---Convert a heading string to camelCase (matching lodash.camelCase behavior).
function M.camel_case(str)
  local words = {}
  for w in str:gmatch("[A-Za-z0-9]+") do
    words[#words + 1] = w
  end
  if #words == 0 then
    return "table"
  end
  local out = { words[1]:lower() }
  for i = 2, #words do
    local w = words[i]:lower()
    out[#out + 1] = w:sub(1, 1):upper() .. w:sub(2)
  end
  return table.concat(out)
end

---Parse an inline YAML scalar / flow collection ({...} or [...]).
local function parse_yaml_scalar(raw)
  local v = vim.trim(raw or "")
  if v == "" or v == "~" or v:lower() == "null" then
    return vim.NIL
  end
  if v:lower() == "true" then
    return true
  end
  if v:lower() == "false" then
    return false
  end
  -- Quoted string
  if (v:sub(1, 1) == '"' and v:sub(-1) == '"') then
    local ok, decoded = pcall(vim.json.decode, v)
    if ok then
      return decoded
    end
    return v:sub(2, -2)
  end
  if (v:sub(1, 1) == "'" and v:sub(-1) == "'") then
    return v:sub(2, -2):gsub("''", "'")
  end
  -- Number
  if v:match("^%-?%d+%.?%d*$") then
    local n = tonumber(v)
    if n ~= nil then
      return n
    end
  end
  -- Flow JSON/YAML array: ["a", "b"]
  if v:sub(1, 1) == "[" and v:sub(-1) == "]" then
    local ok, decoded = pcall(vim.json.decode, v)
    if ok and type(decoded) == "table" then
      return formatter.as_array(decoded, #decoded)
    end
    local items = {}
    local inner = vim.trim(v:sub(2, -2))
    if inner ~= "" then
      for part in inner:gmatch("[^,]+") do
        items[#items + 1] = parse_yaml_scalar(part)
      end
    end
    return formatter.as_array(items, #items)
  end
  -- Flow YAML/JSON object: { type: "number", pattern: "^\\d{8}$" }
  if v:sub(1, 1) == "{" and v:sub(-1) == "}" then
    local ok, decoded = pcall(vim.json.decode, v)
    if ok and type(decoded) == "table" then
      return decoded
    end
    local obj = {}
    local key_order = {}
    local inner = vim.trim(v:sub(2, -2))
    -- Split by commas outside quotes
    local parts = {}
    local buf = {}
    local in_q = nil
    local esc = false
    for idx = 1, #inner do
      local ch = inner:sub(idx, idx)
      if esc then
        buf[#buf + 1] = ch
        esc = false
      elseif ch == "\\" then
        buf[#buf + 1] = ch
        esc = true
      elseif in_q then
        buf[#buf + 1] = ch
        if ch == in_q then
          in_q = nil
        end
      elseif ch == '"' or ch == "'" then
        in_q = ch
        buf[#buf + 1] = ch
      elseif ch == "," then
        parts[#parts + 1] = table.concat(buf)
        buf = {}
      else
        buf[#buf + 1] = ch
      end
    end
    if #buf > 0 then
      parts[#parts + 1] = table.concat(buf)
    end
    for _, part in ipairs(parts) do
      local k, val = part:match("^%s*([%w_%-\"']+)%s*:%s*(.-)%s*$")
      if k then
        k = k:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
        obj[k] = parse_yaml_scalar(val)
        key_order[#key_order + 1] = k
      end
    end
    return formatter.as_object(obj, key_order)
  end
  return v
end

---Lightweight indentation-aware YAML frontmatter parser (pure Lua, zero external deps).
---@param yaml_text string
---@return table
function M.parse_yaml(yaml_text)
  local lines = {}
  for line in (yaml_text .. "\n"):gmatch("(.-)\n") do
    -- Strip pure comment or blank lines
    local trimmed = vim.trim(line)
    if trimmed ~= "" and trimmed:sub(1, 1) ~= "#" then
      local indent = #(line:match("^( *)") or "")
      lines[#lines + 1] = { indent = indent, text = trimmed }
    end
  end

  local idx = 1
  local n = #lines

  local function parse_block(min_indent)
    if idx > n then
      return {}
    end
    -- Detect block list
    if lines[idx].text:sub(1, 2) == "- " or lines[idx].text == "-" then
      local arr = {}
      local list_indent = lines[idx].indent
      while idx <= n and lines[idx].indent == list_indent and (lines[idx].text:sub(1, 2) == "- " or lines[idx].text == "-") do
        local rest = vim.trim(lines[idx].text:sub(2))
        idx = idx + 1
        if rest ~= "" then
          arr[#arr + 1] = parse_yaml_scalar(rest)
        elseif idx <= n and lines[idx].indent > list_indent then
          arr[#arr + 1] = parse_block(lines[idx].indent)
        end
      end
      return formatter.as_array(arr, #arr)
    end

    local obj = {}
    local key_order = {}
    local block_indent = lines[idx].indent
    if block_indent < min_indent then
      return obj
    end

    while idx <= n do
      local cur = lines[idx]
      if cur.indent < block_indent then
        break
      end
      if cur.indent > block_indent then
        -- Unexpected extra indent; stop this block
        break
      end
      local k, rest = cur.text:match("^([%w_%-\"']+)%s*:%s*(.*)$")
      if not k then
        idx = idx + 1
      else
        k = k:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
        rest = vim.trim(rest)
        idx = idx + 1
        if rest == "" then
          if idx <= n and lines[idx].indent > block_indent then
            obj[k] = parse_block(lines[idx].indent)
          else
            obj[k] = {}
          end
        else
          obj[k] = parse_yaml_scalar(rest)
        end
        key_order[#key_order + 1] = k
      end
    end

    return formatter.as_object(obj, key_order)
  end

  return parse_block(0)
end

---Parse a single table cell string using the same type inference rules as markdown-json.
function M.parse_cell_value(val)
  if val == nil then
    return vim.NIL
  end
  local s = vim.trim(val)
  if s == "" then
    return vim.NIL
  end
  local lower = s:lower()
  if lower == "true" then
    return true
  end
  if lower == "false" then
    return false
  end
  if s:match("^%-?%d+%.?%d*$") or s:match("^%-?%d*%.%d+$") then
    local num = tonumber(s)
    if num ~= nil then
      return num
    end
  end
  if (s:sub(1, 1) == "{" and s:sub(-1) == "}") or (s:sub(1, 1) == "[" and s:sub(-1) == "]") then
    local ok, decoded = pcall(vim.json.decode, s)
    if ok then
      return decoded
    end
  end
  return s
end

local function clone_with_meta(v)
  if type(v) ~= "table" or v == vim.NIL or v == parser.NULL then
    return v
  end
  local copy = {}
  for k, val in pairs(v) do
    copy[k] = clone_with_meta(val)
  end
  local mt = getmetatable(v)
  if mt then
    local mt_copy = {}
    for k, val in pairs(mt) do
      if type(val) == "table" then
        mt_copy[k] = vim.deepcopy(val)
      else
        mt_copy[k] = val
      end
    end
    setmetatable(copy, mt_copy)
  end
  return copy
end

local function ensure_key_order(tbl, key)
  local mt = getmetatable(tbl)
  if not mt then
    mt = { __super_json_array = false, __super_json_keys = {} }
    setmetatable(tbl, mt)
  end
  mt.__super_json_keys = mt.__super_json_keys or {}
  for _, existing in ipairs(mt.__super_json_keys) do
    if existing == key then
      return
    end
  end
  mt.__super_json_keys[#mt.__super_json_keys + 1] = key
end

---Set a deep dot-separated path (and [] array suffix) on an object, preserving key insertion order.
function M.set_deep_value(obj, path_str, value)
  local is_array_push = false
  local clean_path = vim.trim(path_str)
  if clean_path:sub(-2) == "[]" then
    is_array_push = true
    clean_path = clean_path:sub(1, -3)
  end

  local parts = {}
  for p in clean_path:gmatch("[^%.]+") do
    parts[#parts + 1] = p
  end
  if #parts == 0 then
    return
  end

  local cur = obj
  for i = 1, #parts - 1 do
    local key = parts[i]
    if type(cur[key]) ~= "table" or cur[key] == vim.NIL then
      cur[key] = formatter.as_object({}, {})
    end
    ensure_key_order(cur, key)
    cur = cur[key]
  end

  local leaf = parts[#parts]
  ensure_key_order(cur, leaf)

  if is_array_push then
    local existing = cur[leaf]
    local mt = type(existing) == "table" and getmetatable(existing) or nil
    if type(existing) == "table" and mt and mt.__super_json_array then
      local next_len = (mt.__super_json_len or #existing) + 1
      existing[next_len] = value
      mt.__super_json_len = next_len
    else
      cur[leaf] = formatter.as_array({ value }, 1)
    end
  else
    cur[leaf] = value
  end
end

local function split_table_row(line)
  local trimmed = vim.trim(line)
  if trimmed:sub(1, 1) == "|" then
    trimmed = trimmed:sub(2)
  end
  if trimmed:sub(-1) == "|" then
    trimmed = trimmed:sub(1, -2)
  end
  local cells = {}
  local buf = {}
  local esc = false
  for i = 1, #trimmed do
    local ch = trimmed:sub(i, i)
    if esc then
      buf[#buf + 1] = ch
      esc = false
    elseif ch == "\\" then
      esc = true
    elseif ch == "|" then
      cells[#cells + 1] = vim.trim(table.concat(buf))
      buf = {}
    else
      buf[#buf + 1] = ch
    end
  end
  cells[#cells + 1] = vim.trim(table.concat(buf))
  return cells
end

local function is_separator_row(line)
  local trimmed = vim.trim(line)
  if not trimmed:find("|", 1, true) then
    return false
  end
  local cells = split_table_row(trimmed)
  if #cells == 0 then
    return false
  end
  for _, c in ipairs(cells) do
    if not c:match("^:?%-+:?$") then
      return false
    end
  end
  return true
end

---Convert a Markdown document (with optional YAML frontmatter & schema) into JSON.
---@param markdown string
---@param opts? { indent?: number, sort_keys?: boolean }
---@return table { json, data, is_valid, errors, error_messages, has_schema, table_count }
function M.convert(markdown, opts)
  opts = opts or {}
  local text = (markdown or ""):gsub("\r\n", "\n")

  local defaults = formatter.as_object({}, {})
  local schema = nil
  local body = text

  -- 1. Extract leading YAML frontmatter
  local fm, rest = text:match("^%-%-%-\n(.-)\n%-%-%-\n?(.*)$")
  if fm then
    local cfg = M.parse_yaml(fm)
    if type(cfg) == "table" then
      if type(cfg.schema) == "table" then
        schema = cfg.schema
      end
      cfg.schema = nil
      local mt = getmetatable(cfg)
      if mt and mt.__super_json_keys then
        local filtered = {}
        for _, k in ipairs(mt.__super_json_keys) do
          if k ~= "schema" then
            filtered[#filtered + 1] = k
          end
        end
        mt.__super_json_keys = filtered
      end
      defaults = cfg
    end
    body = rest
  end

  -- 2. Scan headings and pipe tables (skipping fenced code blocks)
  local lines = {}
  for line in (body .. "\n"):gmatch("(.-)\n") do
    lines[#lines + 1] = line
  end

  local tables = {}
  local last_heading = nil
  local in_fence = false
  local i = 1

  while i <= #lines do
    local line = lines[i]
    local trimmed = vim.trim(line)

    if trimmed:match("^```") then
      in_fence = not in_fence
      i = i + 1
    elseif in_fence then
      i = i + 1
    else
      local heading = trimmed:match("^#+%s+(.-)%s*#*$")
      if heading then
        last_heading = heading
        i = i + 1
      elseif trimmed:find("|", 1, true) and i + 1 <= #lines and is_separator_row(lines[i + 1]) then
        local headers = split_table_row(line)
        local rows = {}
        i = i + 2
        while i <= #lines do
          local rline = vim.trim(lines[i])
          if rline == "" or not rline:find("|", 1, true) then
            break
          end
          rows[#rows + 1] = split_table_row(lines[i])
          i = i + 1
        end
        tables[#tables + 1] = {
          heading = last_heading,
          headers = headers,
          rows = rows,
        }
        last_heading = nil
      else
        i = i + 1
      end
    end
  end

  -- 3. Assemble final Lua data object
  local data
  if #tables > 0 then
    local root_keys = {}
    local root = formatter.as_object({}, root_keys)
    for t_idx, tbl in ipairs(tables) do
      local table_name = tbl.heading and M.camel_case(tbl.heading) or ("table" .. tostring(t_idx))
      local items = {}
      for _, row in ipairs(tbl.rows) do
        local item = clone_with_meta(defaults)
        for col_idx, header in ipairs(tbl.headers) do
          if header ~= "" then
            local val = M.parse_cell_value(row[col_idx])
            M.set_deep_value(item, header, val)
          end
        end
        items[#items + 1] = item
      end
      root[table_name] = formatter.as_array(items, #items)
      root_keys[#root_keys + 1] = table_name
    end
    data = root
  else
    data = defaults
  end

  local json_str = formatter.encode_lua(data, {
    indent = opts.indent ~= nil and opts.indent or 2,
    sort_keys = opts.sort_keys == true,
  })

  local is_valid = true
  local schema_errors = {}
  if schema then
    is_valid, schema_errors = schema_mod.validate(data, schema)
  end

  return {
    json = json_str,
    data = data,
    is_valid = is_valid,
    errors = schema_errors,
    error_messages = schema_mod.format_errors(schema_errors),
    has_schema = schema ~= nil,
    table_count = #tables,
  }
end

---Extract and evaluate all ```test fenced code blocks inside a Markdown document.
---@param markdown string
---@param opts? { indent?: number, sort_keys?: boolean }
---@return table[] blocks list of { index, start_line, end_line, source, result }
function M.convert_test_blocks(markdown, opts)
  local text = (markdown or ""):gsub("\r\n", "\n")
  local lines = {}
  for line in (text .. "\n"):gmatch("(.-)\n") do
    lines[#lines + 1] = line
  end

  local blocks = {}
  local i = 1
  while i <= #lines do
    if vim.trim(lines[i]):match("^```%s*test%s*$") then
      local start_line = i
      local buf = {}
      i = i + 1
      while i <= #lines and not vim.trim(lines[i]):match("^```%s*$") do
        buf[#buf + 1] = lines[i]
        i = i + 1
      end
      local end_line = i
      local src = table.concat(buf, "\n")
      blocks[#blocks + 1] = {
        index = #blocks + 1,
        start_line = start_line,
        end_line = end_line,
        source = src,
        result = M.convert(src, opts),
      }
    end
    i = i + 1
  end

  return blocks
end

return M

-- Deterministic JSON serializer & string transform utilities.
-- Works on both AST nodes (preserving original key order) and plain Lua values.

local parser = require("super_json.core.parser")

local M = {}

local ESCAPE_MAP = {
  ['"'] = '\\"',
  ["\\"] = "\\\\",
  ["\b"] = "\\b",
  ["\f"] = "\\f",
  ["\n"] = "\\n",
  ["\r"] = "\\r",
  ["\t"] = "\\t",
}

function M.escape_json_string(s)
  return '"' .. s:gsub('[%z\1-\31\\"]', function(c)
    if ESCAPE_MAP[c] then
      return ESCAPE_MAP[c]
    end
    return string.format("\\u%04x", c:byte())
  end) .. '"'
end

---Serialize a parsed AST node into JSON.
---@param node table
---@param opts? { indent?: number, sort_keys?: boolean }
function M.encode_ast(node, opts)
  opts = opts or {}
  local indent = opts.indent
  local sort_keys = opts.sort_keys == true
  local pretty = indent and indent > 0

  local function pad(depth)
    if not pretty then
      return ""
    end
    return string.rep(" ", depth * indent)
  end

  local function encode(n, depth)
    if n.type == "null" then
      return "null"
    elseif n.type == "boolean" then
      return n.value and "true" or "false"
    elseif n.type == "number" then
      return n.raw or tostring(n.value)
    elseif n.type == "string" then
      return M.escape_json_string(n.value)
    elseif n.type == "array" then
      if #n.items == 0 then
        return "[]"
      end
      local parts = {}
      for _, item in ipairs(n.items) do
        parts[#parts + 1] = pad(depth + 1) .. encode(item, depth + 1)
      end
      if pretty then
        return "[\n" .. table.concat(parts, ",\n") .. "\n" .. pad(depth) .. "]"
      else
        return "[" .. table.concat(parts, ",") .. "]"
      end
    elseif n.type == "object" then
      if #n.entries == 0 then
        return "{}"
      end
      local entries = n.entries
      if sort_keys then
        entries = {}
        for _, e in ipairs(n.entries) do
          entries[#entries + 1] = e
        end
        table.sort(entries, function(a, b)
          return a.key < b.key
        end)
      end
      local parts = {}
      local sep = pretty and ": " or ":"
      for _, entry in ipairs(entries) do
        parts[#parts + 1] = pad(depth + 1) .. M.escape_json_string(entry.key) .. sep .. encode(entry.value, depth + 1)
      end
      if pretty then
        return "{\n" .. table.concat(parts, ",\n") .. "\n" .. pad(depth) .. "}"
      else
        return "{" .. table.concat(parts, ",") .. "}"
      end
    end
    return "null"
  end

  return encode(node, 0)
end

local function is_array_table(t)
  if type(t) ~= "table" then
    return false
  end
  local mt = getmetatable(t)
  if mt and mt.__super_json_array ~= nil then
    return mt.__super_json_array
  end
  local count = 0
  local max_idx = 0
  for k, _ in pairs(t) do
    if type(k) ~= "number" or k < 1 or math.floor(k) ~= k then
      return false
    end
    count = count + 1
    if k > max_idx then
      max_idx = k
    end
  end
  return count > 0 and count == max_idx
end

---Mark a Lua table explicitly as a JSON array (even when empty or containing holes/nils).
function M.as_array(t, len)
  return setmetatable(t, { __super_json_array = true, __super_json_len = len })
end

---Mark a Lua table explicitly as a JSON object (with optional ordered key list).
function M.as_object(t, key_order)
  return setmetatable(t, { __super_json_array = false, __super_json_keys = key_order })
end

---Serialize a plain Lua value (including vim.NIL, parser.NULL, ordered objects, marked arrays) to JSON.
---@param val any
---@param opts? { indent?: number, sort_keys?: boolean }
function M.encode_lua(val, opts)
  opts = opts or {}
  local indent = opts.indent
  local sort_keys = opts.sort_keys == true
  local pretty = indent and indent > 0

  local function pad(depth)
    if not pretty then
      return ""
    end
    return string.rep(" ", depth * indent)
  end

  local function encode(v, depth)
    if v == nil or v == vim.NIL or v == parser.NULL then
      return "null"
    end
    local tv = type(v)
    if tv == "boolean" then
      return v and "true" or "false"
    elseif tv == "number" then
      if v ~= v or v == math.huge or v == -math.huge then
        return "null"
      end
      if math.floor(v) == v and math.abs(v) < 1e15 then
        return string.format("%.0f", v)
      end
      return tostring(v)
    elseif tv == "string" then
      return M.escape_json_string(v)
    elseif tv == "table" then
      local mt = getmetatable(v)
      if is_array_table(v) then
        local n = (mt and mt.__super_json_len) or #v
        if n == 0 then
          return "[]"
        end
        local parts = {}
        for idx = 1, n do
          parts[#parts + 1] = pad(depth + 1) .. encode(v[idx], depth + 1)
        end
        if pretty then
          return "[\n" .. table.concat(parts, ",\n") .. "\n" .. pad(depth) .. "]"
        else
          return "[" .. table.concat(parts, ",") .. "]"
        end
      else
        local keys = {}
        if not sort_keys and mt and mt.__super_json_keys then
          local seen = {}
          for _, k in ipairs(mt.__super_json_keys) do
            if v[k] ~= nil then
              keys[#keys + 1] = k
              seen[k] = true
            end
          end
          local extra = {}
          for k in pairs(v) do
            if not seen[k] then
              extra[#extra + 1] = tostring(k)
            end
          end
          table.sort(extra)
          for _, k in ipairs(extra) do
            keys[#keys + 1] = k
          end
        else
          for k in pairs(v) do
            keys[#keys + 1] = tostring(k)
          end
          table.sort(keys)
        end
        if #keys == 0 then
          return "{}"
        end
        local sep = pretty and ": " or ":"
        local parts = {}
        for _, k in ipairs(keys) do
          parts[#parts + 1] = pad(depth + 1) .. M.escape_json_string(k) .. sep .. encode(v[k], depth + 1)
        end
        if pretty then
          return "{\n" .. table.concat(parts, ",\n") .. "\n" .. pad(depth) .. "}"
        else
          return "{" .. table.concat(parts, ",") .. "}"
        end
      end
    end
    return "null"
  end

  return encode(val, 0)
end

---Format a raw JSON string.
---@param src string
---@param opts? { indent?: number, sort_keys?: boolean }
function M.format(src, opts)
  opts = opts or {}
  local ast, err = parser.parse(src)
  if err then
    return nil, err
  end
  return M.encode_ast(ast, {
    indent = opts.indent ~= nil and opts.indent or 2,
    sort_keys = opts.sort_keys == true,
  }), nil
end

---Minify a raw JSON string.
function M.minify(src)
  local ast, err = parser.parse(src)
  if err then
    return nil, err
  end
  return M.encode_ast(ast, { indent = 0, sort_keys = false }), nil
end

---Escape a JSON string into a single JSON-encoded string literal.
function M.escape(src)
  return M.escape_json_string(src)
end

---Unescape a JSON-encoded string literal back into raw text.
function M.unescape(src)
  local trimmed = vim.trim(src)
  local ast, err = parser.parse(trimmed)
  if err then
    return nil, err
  end
  if ast.type ~= "string" then
    return nil, { message = "Input is not a JSON string literal", line = 1, col = 1 }
  end
  return ast.value, nil
end

return M

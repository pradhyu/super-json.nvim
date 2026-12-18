-- Cursor-to-JSONPath & jq-path resolver + lightweight pure-Lua path evaluator.

local M = {}

local function is_simple_ident(key)
  return key:match("^[A-Za-z_][A-Za-z0-9_]*$") ~= nil
end

---Format path segments as standard JSONPath (e.g., $.claims[0].patient["first-name"])
function M.format_jsonpath(segments)
  local out = { "$" }
  for _, seg in ipairs(segments) do
    if type(seg) == "number" then
      out[#out + 1] = "[" .. tostring(seg) .. "]"
    elseif is_simple_ident(seg) then
      out[#out + 1] = "." .. seg
    else
      out[#out + 1] = '["' .. seg:gsub('"', '\\"') .. '"]'
    end
  end
  return table.concat(out)
end

---Format path segments as jq filter path (e.g., .claims[0].patient["first-name"])
function M.format_jq_path(segments)
  if #segments == 0 then
    return "."
  end
  local out = {}
  for _, seg in ipairs(segments) do
    if type(seg) == "number" then
      if #out == 0 then
        out[#out + 1] = ".[" .. tostring(seg) .. "]"
      else
        out[#out + 1] = "[" .. tostring(seg) .. "]"
      end
    elseif is_simple_ident(seg) then
      out[#out + 1] = "." .. seg
    else
      local prefix = (#out == 0) and "." or ""
      out[#out + 1] = prefix .. '["' .. seg:gsub('"', '\\"') .. '"]'
    end
  end
  return table.concat(out)
end

local function pos_in_span(line, col, sl, sc, el, ec)
  if line < sl or line > el then
    return false
  end
  if line == sl and col < sc then
    return false
  end
  if line == el and col > ec then
    return false
  end
  return true
end

---Find the deepest AST node and path segments containing (line, col) (1-indexed).
---@param ast table
---@param line number 1-indexed
---@param col number 1-indexed
---@return table segments
---@return table|nil node
function M.path_at_position(ast, line, col)
  local segments = {}
  local found = ast

  local function descend(node)
    if not node then
      return
    end
    if node.type == "object" then
      for _, entry in ipairs(node.entries) do
        local kn = entry.key_node
        local vn = entry.value
        -- Match if cursor is on the key, the colon/gap, or anywhere inside the value
        if pos_in_span(line, col, kn.start_line, kn.start_col, vn.end_line, vn.end_col) then
          segments[#segments + 1] = entry.key
          found = vn
          descend(vn)
          return
        end
      end
    elseif node.type == "array" then
      for idx, item in ipairs(node.items) do
        if pos_in_span(line, col, item.start_line, item.start_col, item.end_line, item.end_col) then
          segments[#segments + 1] = idx - 1 -- 0-based JSONPath index
          found = item
          descend(item)
          return
        end
      end
    end
  end

  if ast and pos_in_span(line, col, ast.start_line, ast.start_col, ast.end_line, ast.end_col) then
    descend(ast)
  end

  return segments, found
end

---Find an AST node by JSON Pointer (e.g. "/invalidTable/1/id") for diagnostic line mapping.
---@param ast table
---@param pointer string
---@return table|nil node
function M.find_by_pointer(ast, pointer)
  if not ast or not pointer or pointer == "" or pointer == "/" then
    return ast
  end
  local node = ast
  for part in pointer:gmatch("[^/]+") do
    local unescaped = part:gsub("~1", "/"):gsub("~0", "~")
    if node.type == "object" then
      node = node.map[unescaped]
    elseif node.type == "array" then
      local idx = tonumber(unescaped)
      if idx ~= nil then
        node = node.items[idx + 1]
      else
        return nil
      end
    else
      return nil
    end
    if not node then
      return nil
    end
  end
  return node
end

---Lightweight pure-Lua jq-style path query fallback (supports `.`, `.a.b`, `.a[0]`, `.a[]`).
function M.eval_simple_query(ast, query)
  local q = vim.trim(query or ".")
  if q == "" or q == "." then
    return ast
  end
  if q:sub(1, 1) == "$" then
    q = q:sub(2)
  end
  if q:sub(1, 1) == "." then
    q = q:sub(2)
  end

  local current = { ast }
  local pos = 1
  local qlen = #q

  while pos <= qlen do
    local ch = q:sub(pos, pos)
    if ch == "." then
      pos = pos + 1
    elseif ch == "[" then
      local close = q:find("]", pos, true)
      if not close then
        return nil, "Unclosed '[' in query"
      end
      local inside = vim.trim(q:sub(pos + 1, close - 1))
      local next_nodes = {}
      if inside == "" then
        for _, n in ipairs(current) do
          if n.type == "array" then
            for _, item in ipairs(n.items) do
              next_nodes[#next_nodes + 1] = item
            end
          elseif n.type == "object" then
            for _, entry in ipairs(n.entries) do
              next_nodes[#next_nodes + 1] = entry.value
            end
          end
        end
      elseif inside:match("^%-?%d+$") then
        local idx = tonumber(inside)
        for _, n in ipairs(current) do
          if n.type == "array" then
            local target = idx >= 0 and (idx + 1) or (#n.items + idx + 1)
            if n.items[target] then
              next_nodes[#next_nodes + 1] = n.items[target]
            end
          end
        end
      else
        local key = inside:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
        for _, n in ipairs(current) do
          if n.type == "object" and n.map[key] then
            next_nodes[#next_nodes + 1] = n.map[key]
          end
        end
      end
      current = next_nodes
      pos = close + 1
    else
      local s, e = q:find("^[^%.%[]+", pos)
      if not s then
        break
      end
      local key = q:sub(s, e)
      local next_nodes = {}
      for _, n in ipairs(current) do
        if n.type == "object" and n.map[key] then
          next_nodes[#next_nodes + 1] = n.map[key]
        end
      end
      current = next_nodes
      pos = e + 1
    end
  end

  if #current == 1 then
    return current[1]
  end
  return {
    type = "array",
    items = current,
    start_line = 1,
    start_col = 1,
    end_line = 1,
    end_col = 1,
  }
end

return M

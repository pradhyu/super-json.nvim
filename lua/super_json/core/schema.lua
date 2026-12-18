-- Pure-Lua JSON Schema validator (Draft-07 / 2020-12 subset) + Neovim diagnostics bridge.

local parser = require("super_json.core.parser")
local jsonpath = require("super_json.core.jsonpath")

local M = {}

local DIAG_NS = vim.api.nvim_create_namespace("super_json_diagnostics")
M.DIAG_NS = DIAG_NS

local FORMAT_CHECKERS = {
  email = function(s)
    return s:match("^[^%s@]+@[^%s@]+%.[^%s@]+$") ~= nil
  end,
  date = function(s)
    local y, m, d = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if not y then
      return false
    end
    local mn, dn = tonumber(m), tonumber(d)
    return mn >= 1 and mn <= 12 and dn >= 1 and dn <= 31
  end,
  ["date-time"] = function(s)
    return s:match("^%d%d%d%d%-%d%d%-%d%d[T ]%d%d:%d%d:%d%d") ~= nil
  end,
  uri = function(s)
    return s:match("^[A-Za-z][A-Za-z0-9+%.%-]*://") ~= nil
  end,
  uuid = function(s)
    return s:match("^[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]%-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]%-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]%-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]%-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]$") ~= nil
  end,
  ipv4 = function(s)
    local a, b, c, d = s:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    if not a then
      return false
    end
    local function ok(x)
      local n = tonumber(x)
      return n and n >= 0 and n <= 255
    end
    return ok(a) and ok(b) and ok(c) and ok(d)
  end,
}

local function match_regex(str, pattern)
  local ok, rx = pcall(vim.regex, "\\v" .. pattern)
  if ok and rx then
    return rx:match_str(str) ~= nil
  end
  -- Fallback: convert simple \d to %d for Lua patterns
  local lua_pat = pattern:gsub("\\d", "%%d"):gsub("\\w", "%%w"):gsub("\\s", "%%s")
  local ok2, res = pcall(string.match, str, lua_pat)
  return ok2 and res ~= nil
end

local function detect_json_type(val)
  if val == nil or val == vim.NIL or val == parser.NULL then
    return "null"
  end
  local tv = type(val)
  if tv == "boolean" then
    return "boolean"
  elseif tv == "string" then
    return "string"
  elseif tv == "number" then
    if math.floor(val) == val then
      return "integer"
    end
    return "number"
  elseif tv == "table" then
    local mt = getmetatable(val)
    if mt and mt.__super_json_array ~= nil then
      return mt.__super_json_array and "array" or "object"
    end
    local count, max_idx = 0, 0
    for k in pairs(val) do
      if type(k) ~= "number" or k < 1 or math.floor(k) ~= k then
        return "object"
      end
      count = count + 1
      if k > max_idx then
        max_idx = k
      end
    end
    if count > 0 and count == max_idx then
      return "array"
    end
    return "object"
  end
  return "null"
end

local function type_matches(expected, actual)
  if expected == actual then
    return true
  end
  if expected == "number" and actual == "integer" then
    return true
  end
  return false
end

local function deep_equal(a, b)
  if a == b then
    return true
  end
  if type(a) ~= "table" or type(b) ~= "table" then
    return false
  end
  for k, v in pairs(a) do
    if not deep_equal(v, b[k]) then
      return false
    end
  end
  for k in pairs(b) do
    if a[k] == nil then
      return false
    end
  end
  return true
end

---Validate a Lua value against a JSON Schema table.
---@param data any
---@param schema table
---@return boolean valid
---@return table[] errors list of { pointer, message }
function M.validate(data, schema)
  if type(schema) ~= "table" then
    return true, {}
  end
  local errors = {}

  local function add_err(ptr, msg)
    errors[#errors + 1] = {
      pointer = ptr == "" and "/" or ptr,
      message = msg,
    }
  end

  local function check(val, sch, ptr)
    if type(sch) ~= "table" then
      return
    end

    local actual_type = detect_json_type(val)

    -- type
    if sch.type then
      if type(sch.type) == "string" then
        if not type_matches(sch.type, actual_type) then
          add_err(ptr, "must be " .. sch.type)
          return
        end
      elseif type(sch.type) == "table" then
        local matched = false
        for _, t in ipairs(sch.type) do
          if type_matches(t, actual_type) then
            matched = true
            break
          end
        end
        if not matched then
          add_err(ptr, "must be one of: " .. table.concat(sch.type, ", "))
          return
        end
      end
    end

    -- enum
    if type(sch.enum) == "table" then
      local found = false
      for _, allowed in ipairs(sch.enum) do
        if deep_equal(val, allowed) then
          found = true
          break
        end
      end
      if not found then
        add_err(ptr, "must be equal to one of the allowed values")
      end
    end

    -- const
    if sch.const ~= nil and not deep_equal(val, sch.const) then
      add_err(ptr, "must be equal to constant " .. tostring(sch.const))
    end

    -- string constraints
    if actual_type == "string" then
      if sch.minLength and #val < sch.minLength then
        add_err(ptr, "must NOT have fewer than " .. tostring(sch.minLength) .. " characters")
      end
      if sch.maxLength and #val > sch.maxLength then
        add_err(ptr, "must NOT have more than " .. tostring(sch.maxLength) .. " characters")
      end
      if sch.pattern and not match_regex(val, sch.pattern) then
        add_err(ptr, 'must match pattern "' .. sch.pattern .. '"')
      end
      if sch.format and FORMAT_CHECKERS[sch.format] then
        if not FORMAT_CHECKERS[sch.format](val) then
          add_err(ptr, 'must match format "' .. sch.format .. '"')
        end
      end
    end

    -- number constraints
    if actual_type == "number" or actual_type == "integer" then
      if sch.minimum and val < sch.minimum then
        add_err(ptr, "must be >= " .. tostring(sch.minimum))
      end
      if sch.maximum and val > sch.maximum then
        add_err(ptr, "must be <= " .. tostring(sch.maximum))
      end
      if sch.exclusiveMinimum and val <= sch.exclusiveMinimum then
        add_err(ptr, "must be > " .. tostring(sch.exclusiveMinimum))
      end
      if sch.exclusiveMaximum and val >= sch.exclusiveMaximum then
        add_err(ptr, "must be < " .. tostring(sch.exclusiveMaximum))
      end
    end

    -- array constraints
    if actual_type == "array" and type(val) == "table" then
      local mt = getmetatable(val)
      local len = (mt and mt.__super_json_len) or #val
      if sch.minItems and len < sch.minItems then
        add_err(ptr, "must NOT have fewer than " .. tostring(sch.minItems) .. " items")
      end
      if sch.maxItems and len > sch.maxItems then
        add_err(ptr, "must NOT have more than " .. tostring(sch.maxItems) .. " items")
      end
      if type(sch.items) == "table" then
        for idx = 1, len do
          check(val[idx], sch.items, ptr .. "/" .. tostring(idx - 1))
        end
      end
    end

    -- object constraints
    if actual_type == "object" and type(val) == "table" then
      if type(sch.required) == "table" then
        for _, req in ipairs(sch.required) do
          if val[req] == nil or val[req] == vim.NIL or val[req] == parser.NULL then
            add_err(ptr, "must have required property '" .. tostring(req) .. "'")
          end
        end
      end
      if type(sch.properties) == "table" then
        for prop, prop_schema in pairs(sch.properties) do
          if val[prop] ~= nil then
            local escaped = tostring(prop):gsub("~", "~0"):gsub("/", "~1")
            check(val[prop], prop_schema, ptr .. "/" .. escaped)
          end
        end
      end
      if sch.additionalProperties == false and type(sch.properties) == "table" then
        for k in pairs(val) do
          if sch.properties[k] == nil then
            add_err(ptr, "must NOT have additional property '" .. tostring(k) .. "'")
          end
        end
      end
    end
  end

  check(data, schema, "")
  return #errors == 0, errors
end

---Format schema error objects into human-readable strings (Ajv-style).
function M.format_errors(errors)
  local out = {}
  for _, e in ipairs(errors or {}) do
    out[#out + 1] = string.format("%s %s", e.pointer, e.message)
  end
  return out
end

---Apply JSON parse or schema errors as Neovim diagnostics on a JSON buffer.
function M.set_diagnostics(bufnr, ast, parse_err, schema_errors)
  local diags = {}
  if parse_err then
    diags[#diags + 1] = {
      lnum = math.max(0, (parse_err.line or 1) - 1),
      col = math.max(0, (parse_err.col or 1) - 1),
      severity = vim.diagnostic.severity.ERROR,
      source = "super-json",
      message = parse_err.message,
    }
  elseif schema_errors then
    for _, err in ipairs(schema_errors) do
      local node = ast and jsonpath.find_by_pointer(ast, err.pointer) or nil
      local lnum = node and math.max(0, node.start_line - 1) or 0
      local col = node and math.max(0, node.start_col - 1) or 0
      diags[#diags + 1] = {
        lnum = lnum,
        col = col,
        severity = vim.diagnostic.severity.WARN,
        source = "super-json(schema)",
        message = string.format("%s %s", err.pointer, err.message),
      }
    end
  end
  vim.diagnostic.set(DIAG_NS, bufnr, diags, {})
  return diags
end

function M.clear_diagnostics(bufnr)
  vim.diagnostic.reset(DIAG_NS, bufnr)
end

return M

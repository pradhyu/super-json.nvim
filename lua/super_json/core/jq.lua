-- Async & sync jq query engine with pure-Lua JSONPath fallback.

local config = require("super_json.config")
local parser = require("super_json.core.parser")
local formatter = require("super_json.core.formatter")
local jsonpath = require("super_json.core.jsonpath")

local M = {}

function M.has_jq()
  local bin = config.options.jq_bin or "jq"
  return vim.fn.executable(bin) == 1
end

local function fallback_eval(json_text, query)
  local ast, err = parser.parse(json_text)
  if err then
    return nil, string.format("JSON parse error at L%d:%d: %s", err.line, err.col, err.message)
  end
  local node, qerr = jsonpath.eval_simple_query(ast, query)
  if qerr then
    return nil, qerr
  end
  if not node then
    return "null", nil
  end
  return formatter.encode_ast(node, { indent = config.options.indent or 2 }), nil
end

---Run a jq filter synchronously.
---@param json_text string
---@param query string
---@return string|nil output
---@return string|nil error_msg
function M.run_sync(json_text, query)
  local q = vim.trim(query or ".")
  if q == "" then
    q = "."
  end
  if not M.has_jq() then
    return fallback_eval(json_text, q)
  end

  local bin = config.options.jq_bin or "jq"
  local res = vim.system({ bin, q }, { stdin = json_text, text = true }):wait()
  if res.code ~= 0 then
    local msg = vim.trim(res.stderr or res.stdout or "jq exited with error")
    return nil, msg
  end
  return vim.trim(res.stdout or ""), nil
end

---Run a jq filter asynchronously.
---@param json_text string
---@param query string
---@param callback fun(output: string|nil, err: string|nil)
function M.run_async(json_text, query, callback)
  local q = vim.trim(query or ".")
  if q == "" then
    q = "."
  end
  if not M.has_jq() then
    local out, err = fallback_eval(json_text, q)
    vim.schedule(function()
      callback(out, err)
    end)
    return
  end

  local bin = config.options.jq_bin or "jq"
  vim.system({ bin, q }, { stdin = json_text, text = true }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        local msg = vim.trim(res.stderr or res.stdout or "jq error")
        callback(nil, msg)
      else
        callback(vim.trim(res.stdout or ""), nil)
      end
    end)
  end)
end

return M

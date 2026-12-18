-- Live JSONPath winbar breadcrumb with changedtick AST caching.

local config = require("super_json.config")
local parser = require("super_json.core.parser")
local jsonpath = require("super_json.core.jsonpath")

local M = {}

local cache = {} -- bufnr -> { tick, ast, err }
local enabled = true

local function get_ast(bufnr)
  local tick = vim.api.nvim_buf_get_changedtick(bufnr)
  local entry = cache[bufnr]
  if entry and entry.tick == tick then
    return entry.ast, entry.err
  end
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  -- Guard against huge files blocking CursorMoved
  if line_count > 15000 then
    return nil, nil
  end
  local src = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
  local ast, err = parser.parse(src)
  cache[bufnr] = { tick = tick, ast = ast, err = err }
  return ast, err
end

function M.update(win, bufnr)
  if not enabled then
    return
  end
  win = win or vim.api.nvim_get_current_win()
  bufnr = bufnr or vim.api.nvim_win_get_buf(win)
  if not vim.api.nvim_win_is_valid(win) or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  if vim.bo[bufnr].buftype ~= "" then
    return
  end
  local ft = vim.bo[bufnr].filetype
  if ft ~= "json" and ft ~= "jsonc" then
    return
  end

  local ast, err = get_ast(bufnr)
  local prefix = config.options.breadcrumb.prefix or "󰘦 "
  if err then
    vim.wo[win].winbar = string.format("%%#DiagnosticError# %sInvalid JSON (L%d:%d) %%*", prefix, err.line, err.col)
    return
  end
  if not ast then
    return
  end

  local cur = vim.api.nvim_win_get_cursor(win)
  local segs, node = jsonpath.path_at_position(ast, cur[1], cur[2] + 1)
  local jp = jsonpath.format_jsonpath(segs):gsub("%%", "%%%%")
  local ntype = node and (" [" .. node.type .. "]") or ""
  vim.wo[win].winbar = string.format("%%#Identifier# %s%s%%#Comment#%s%%*", prefix, jp, ntype)
end

function M.toggle()
  enabled = not enabled
  local win = vim.api.nvim_get_current_win()
  if not enabled then
    vim.wo[win].winbar = ""
    vim.notify("super-json: JSONPath breadcrumb disabled.", vim.log.levels.INFO)
  else
    M.update(win, vim.api.nvim_get_current_buf())
    vim.notify("super-json: JSONPath breadcrumb enabled.", vim.log.levels.INFO)
  end
  return enabled
end

function M.attach()
  enabled = config.options.breadcrumb.enabled ~= false
  local grp = vim.api.nvim_create_augroup("SuperJsonBreadcrumb", { clear = true })
  if config.options.breadcrumb.auto_attach ~= false then
    vim.api.nvim_create_autocmd({ "BufEnter", "CursorMoved", "BufWritePost" }, {
      group = grp,
      pattern = { "*.json", "*.jsonc" },
      callback = function(ev)
        M.update(vim.api.nvim_get_current_win(), ev.buf)
      end,
    })
  end
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = grp,
    callback = function(ev)
      cache[ev.buf] = nil
    end,
  })
end

return M

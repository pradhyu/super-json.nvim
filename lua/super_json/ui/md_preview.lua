-- Side-by-side Markdown -> JSON Converter & Live Auto-Sync Preview.
-- Works on both full Markdown documents (frontmatter + tables) and ```test fenced blocks.

local config = require("super_json.config")
local parser = require("super_json.core.parser")
local md_to_json = require("super_json.core.md_to_json")
local schema_mod = require("super_json.core.schema")
local help_ui = require("super_json.ui.help")

local M = {}

local NS = vim.api.nvim_create_namespace("super_json_md_preview")

local sessions = {} -- src_buf -> { out_buf, out_win, live, timer, augroup }

local function render_session(src_buf)
  local sess = sessions[src_buf]
  if not sess or not vim.api.nvim_buf_is_valid(src_buf) or not vim.api.nvim_buf_is_valid(sess.out_buf) then
    return nil
  end

  local src = table.concat(vim.api.nvim_buf_get_lines(src_buf, 0, -1, false), "\n")
  local opts = {
    indent = config.options.indent or 2,
    sort_keys = config.options.sort_keys == true,
  }

  local res = md_to_json.convert(src, opts)
  local mode_label = "document"

  -- If the document has ```test blocks and no top-level tables, evaluate ```test blocks automatically!
  local test_blocks = md_to_json.convert_test_blocks(src, opts)
  if res.table_count == 0 and #test_blocks > 0 then
    mode_label = string.format("%d ```test block%s", #test_blocks, #test_blocks == 1 and "" or "s")
    if #test_blocks == 1 then
      res = test_blocks[1].result
    else
      -- Combine multiple ```test blocks cleanly into a JSON array or numbered preview
      local parts = {}
      local all_valid = true
      local all_errors = {}
      local all_msgs = {}
      for _, blk in ipairs(test_blocks) do
        parts[#parts + 1] = string.format("// Block #%d (L%d-L%d)%s\n%s",
          blk.index,
          blk.start_line,
          blk.end_line,
          blk.result.is_valid and "" or (" — ⚠ " .. table.concat(blk.result.error_messages, "; ")),
          blk.result.json
        )
        if not blk.result.is_valid then
          all_valid = false
          for _, e in ipairs(blk.result.errors) do
            all_errors[#all_errors + 1] = e
          end
          for _, m in ipairs(blk.result.error_messages) do
            all_msgs[#all_msgs + 1] = string.format("[Block #%d] %s", blk.index, m)
          end
        end
      end
      res = {
        json = table.concat(parts, "\n\n"),
        is_valid = all_valid,
        errors = all_errors,
        error_messages = all_msgs,
        has_schema = true,
        table_count = #test_blocks,
      }
    end
  end

  local out_lines = vim.split(res.json, "\n", { plain = true })
  vim.bo[sess.out_buf].modifiable = true
  vim.api.nvim_buf_set_lines(sess.out_buf, 0, -1, false, out_lines)
  vim.bo[sess.out_buf].modifiable = false
  vim.bo[sess.out_buf].filetype = (#test_blocks > 1 and mode_label:find("blocks")) and "jsonc" or "json"

  -- Clear & re-apply inline validation banner + Neovim diagnostics
  vim.api.nvim_buf_clear_namespace(sess.out_buf, NS, 0, -1)
  if config.options.md_preview.show_diagnostics ~= false then
    local ast = parser.parse(res.json)
    if not res.is_valid then
      schema_mod.set_diagnostics(sess.out_buf, ast, nil, res.errors)
      local virt_lines = {
        { { "────────────────────────────────────────────────────────", "DiagnosticError" } },
      }
      for _, msg in ipairs(res.error_messages) do
        virt_lines[#virt_lines + 1] = { { " ⚠ Schema Error: " .. msg, "DiagnosticError" } }
      end
      pcall(vim.api.nvim_buf_set_extmark, sess.out_buf, NS, math.max(0, #out_lines - 1), 0, {
        virt_lines = virt_lines,
      })
    else
      schema_mod.clear_diagnostics(sess.out_buf)
    end
  end

  if sess.out_win and vim.api.nvim_win_is_valid(sess.out_win) then
    local status
    if not res.is_valid then
      status = string.format("%%#DiagnosticError# ⚠ %d Schema Error(s) %%*", #res.errors)
    elseif res.has_schema then
      status = "%#DiagnosticOk# ✓ Schema Valid %*"
    else
      status = "%#Comment# JSON Ready %*"
    end
    local sync_badge = sess.live and " [LIVE]" or ""
    vim.wo[sess.out_win].winbar = string.format(
      " 󰘦 Markdown → JSON (%s)%s │%s│ y yank │ w save │ ? help │ q close ",
      mode_label,
      sync_badge,
      status
    )
  end

  sess.last_result = res
  return res
end

function M.close(src_buf)
  src_buf = src_buf or vim.api.nvim_get_current_buf()
  local sess = sessions[src_buf]
  if not sess then
    return
  end
  if sess.timer then
    sess.timer:stop()
    sess.timer:close()
  end
  if sess.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, sess.augroup)
  end
  if sess.out_win and vim.api.nvim_win_is_valid(sess.out_win) then
    pcall(vim.api.nvim_win_close, sess.out_win, true)
  end
  sessions[src_buf] = nil
end

---Convert the current Markdown buffer to JSON side-by-side.
---@param src_buf? number
---@param opts? { live?: boolean }
function M.open(src_buf, opts)
  opts = opts or {}
  src_buf = src_buf or vim.api.nvim_get_current_buf()
  local src_win = vim.api.nvim_get_current_win()
  local live = opts.live == true

  if sessions[src_buf] and sessions[src_buf].out_win and vim.api.nvim_win_is_valid(sessions[src_buf].out_win) then
    sessions[src_buf].live = live
    return render_session(src_buf)
  end

  local out_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[out_buf].buftype = "nofile"
  vim.bo[out_buf].bufhidden = "wipe"
  vim.bo[out_buf].swapfile = false
  vim.bo[out_buf].filetype = "json"
  local base = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(src_buf), ":t:r")
  if base == "" then
    base = "markdown"
  end
  pcall(vim.api.nvim_buf_set_name, out_buf, "super-json://md/" .. base .. ".json")

  local split_mode = config.options.md_preview.split or "vertical"
  local out_win
  if split_mode == "horizontal" then
    vim.cmd("belowright split")
    out_win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(out_win, out_buf)
  elseif split_mode == "float" then
    local w = math.floor(vim.o.columns * 0.72)
    local h = math.floor(vim.o.lines * 0.78)
    out_win = vim.api.nvim_open_win(out_buf, true, {
      relative = "editor",
      width = w,
      height = h,
      row = math.floor((vim.o.lines - h) / 2),
      col = math.floor((vim.o.columns - w) / 2),
      style = "minimal",
      border = "rounded",
      title = " 󰘦 Markdown → JSON ",
      title_pos = "center",
    })
  else
    vim.cmd("rightbelow vsplit")
    out_win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(out_win, out_buf)
  end

  local sess = {
    src_buf = src_buf,
    out_buf = out_buf,
    out_win = out_win,
    live = live,
    timer = nil,
    augroup = nil,
    last_result = nil,
  }
  sessions[src_buf] = sess

  local res = render_session(src_buf)

  -- Return focus to source buffer when in live preview mode
  if live and vim.api.nvim_win_is_valid(src_win) then
    vim.api.nvim_set_current_win(src_win)
  end

  if live then
    sess.augroup = vim.api.nvim_create_augroup("SuperJsonMdLive_" .. tostring(src_buf), { clear = true })
    vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "BufWritePost" }, {
      group = sess.augroup,
      buffer = src_buf,
      callback = function()
        if not sessions[src_buf] then
          return
        end
        if sess.timer then
          sess.timer:stop()
        else
          sess.timer = vim.uv.new_timer()
        end
        local delay = config.options.md_preview.debounce_ms or 180
        sess.timer:start(delay, 0, vim.schedule_wrap(function()
          render_session(src_buf)
        end))
      end,
    })
    vim.api.nvim_create_autocmd("BufWipeout", {
      group = sess.augroup,
      buffer = out_buf,
      callback = function()
        M.close(src_buf)
      end,
    })
  end

  -- Keymaps inside JSON output window
  vim.keymap.set("n", "?", function()
    help_ui.open("markdown")
  end, { buffer = out_buf, silent = true, desc = "Show Markdown->JSON Help & Examples" })

  vim.keymap.set("n", "q", function()
    M.close(src_buf)
  end, { buffer = out_buf, silent = true, desc = "Close Markdown->JSON preview" })

  vim.keymap.set("n", "y", function()
    if sess.last_result then
      vim.fn.setreg("+", sess.last_result.json)
      vim.fn.setreg('"', sess.last_result.json)
      vim.notify("super-json: Copied converted JSON to clipboard.", vim.log.levels.INFO)
    end
  end, { buffer = out_buf, silent = true, desc = "Yank converted JSON" })

  vim.keymap.set("n", "w", function()
    if not sess.last_result then
      return
    end
    local default_path = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(src_buf), ":r") .. ".json"
    vim.ui.input({ prompt = "Save JSON to: ", default = default_path, completion = "file" }, function(path)
      if path and vim.trim(path) ~= "" then
        vim.fn.writefile(vim.split(sess.last_result.json, "\n", { plain = true }), path)
        vim.notify("super-json: Saved JSON to " .. path, vim.log.levels.INFO)
      end
    end)
  end, { buffer = out_buf, silent = true, desc = "Save converted JSON to file" })

  if res and not res.is_valid then
    vim.notify("super-json: Schema Validation Errors: " .. table.concat(res.error_messages, "; "), vim.log.levels.WARN)
  end

  return res
end

function M.toggle_live(src_buf)
  src_buf = src_buf or vim.api.nvim_get_current_buf()
  if sessions[src_buf] and sessions[src_buf].out_win and vim.api.nvim_win_is_valid(sessions[src_buf].out_win) then
    M.close(src_buf)
    return false
  end
  M.open(src_buf, { live = true })
  return true
end

return M

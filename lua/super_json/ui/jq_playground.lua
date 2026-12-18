-- Interactive live jq Query Playground (2-pane floating prompt + live JSON preview).

local config = require("super_json.config")
local jq = require("super_json.core.jq")
local help_ui = require("super_json.ui.help")

local M = {}

local history = { "." }
local history_idx = 1

local state = {
  src_buf = nil,
  src_text = nil,
  prompt_buf = nil,
  prompt_win = nil,
  out_buf = nil,
  out_win = nil,
  last_output = "",
  timer = nil,
}

local function close_playground()
  if state.timer then
    state.timer:stop()
    state.timer:close()
    state.timer = nil
  end
  if state.prompt_win and vim.api.nvim_win_is_valid(state.prompt_win) then
    pcall(vim.api.nvim_win_close, state.prompt_win, true)
  end
  if state.out_win and vim.api.nvim_win_is_valid(state.out_win) then
    pcall(vim.api.nvim_win_close, state.out_win, true)
  end
  state.prompt_win = nil
  state.out_win = nil
  state.prompt_buf = nil
  state.out_buf = nil
end

local function set_output(text, is_error)
  if not state.out_buf or not vim.api.nvim_buf_is_valid(state.out_buf) then
    return
  end
  local lines = vim.split(text or "", "\n", { plain = true })
  vim.bo[state.out_buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.out_buf, 0, -1, false, lines)
  vim.bo[state.out_buf].modifiable = false
  vim.bo[state.out_buf].filetype = is_error and "text" or "json"
  if not is_error then
    state.last_output = text or ""
  end
  if state.out_win and vim.api.nvim_win_is_valid(state.out_win) then
    local engine = jq.has_jq() and "jq" or "lua-path"
    local badge = is_error and " ⚠ Error " or string.format(" ✓ %d lines (%s) ", #lines, engine)
    pcall(vim.api.nvim_win_set_config, state.out_win, {
      title = " JSON Output —" .. badge .. "│ <C-y> yank │ <C-s> split │ <C-r> replace │ ? help │ q close ",
      title_pos = "center",
    })
  end
end

local function evaluate_now()
  if not state.prompt_buf or not vim.api.nvim_buf_is_valid(state.prompt_buf) then
    return
  end
  local query = vim.trim(vim.api.nvim_buf_get_lines(state.prompt_buf, 0, 1, false)[1] or ".")
  if query == "" then
    query = "."
  end
  jq.run_async(state.src_text, query, function(out, err)
    if err then
      set_output("Error: " .. err, true)
    else
      set_output(out or "null", false)
    end
  end)
end

local function schedule_eval()
  if state.timer then
    state.timer:stop()
  else
    state.timer = vim.uv.new_timer()
  end
  local delay = config.options.jq_debounce_ms or 120
  state.timer:start(delay, 0, vim.schedule_wrap(evaluate_now))
end

---Open the live jq Query Playground for a JSON buffer.
---@param src_buf? number
---@param initial_query? string
function M.open(src_buf, initial_query)
  close_playground()

  src_buf = src_buf or vim.api.nvim_get_current_buf()
  local text = table.concat(vim.api.nvim_buf_get_lines(src_buf, 0, -1, false), "\n")
  if vim.trim(text) == "" then
    vim.notify("super-json: Buffer is empty.", vim.log.levels.WARN)
    return false
  end

  state.src_buf = src_buf
  state.src_text = text

  local total_w = math.min(math.floor(vim.o.columns * 0.84), 120)
  local total_h = math.min(math.floor(vim.o.lines * 0.78), 38)
  local start_col = math.floor((vim.o.columns - total_w) / 2)
  local start_row = math.floor((vim.o.lines - total_h) / 2)

  -- Top prompt window (1 line)
  state.prompt_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[state.prompt_buf].buftype = "nofile"
  vim.bo[state.prompt_buf].bufhidden = "wipe"
  vim.bo[state.prompt_buf].swapfile = false
  local init_q = initial_query or history[#history] or "."
  vim.api.nvim_buf_set_lines(state.prompt_buf, 0, -1, false, { init_q })

  state.prompt_win = vim.api.nvim_open_win(state.prompt_buf, true, {
    relative = "editor",
    width = total_w,
    height = 1,
    row = start_row,
    col = start_col,
    style = "minimal",
    border = "rounded",
    title = jq.has_jq() and " 󰘦 jq Filter (live) " or " 󰘦 JSONPath Filter (jq not found, Lua fallback) ",
    title_pos = "left",
  })

  -- Bottom output preview window
  state.out_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[state.out_buf].buftype = "nofile"
  vim.bo[state.out_buf].bufhidden = "wipe"
  vim.bo[state.out_buf].swapfile = false
  vim.bo[state.out_buf].filetype = "json"
  vim.bo[state.out_buf].modifiable = false

  state.out_win = vim.api.nvim_open_win(state.out_buf, false, {
    relative = "editor",
    width = total_w,
    height = math.max(8, total_h - 4),
    row = start_row + 3,
    col = start_col,
    style = "minimal",
    border = "rounded",
    title = " JSON Output ",
    title_pos = "center",
  })
  vim.wo[state.out_win].number = true
  vim.wo[state.out_win].wrap = false

  -- Live evaluation on text change
  local grp = vim.api.nvim_create_augroup("SuperJsonJqPlayground", { clear = true })
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = grp,
    buffer = state.prompt_buf,
    callback = schedule_eval,
  })

  local function push_history(q)
    if q ~= "" and history[#history] ~= q then
      history[#history + 1] = q
      history_idx = #history
    end
  end

  local function yank_output()
    vim.fn.setreg("+", state.last_output)
    vim.fn.setreg('"', state.last_output)
    vim.notify("super-json: Copied jq output to clipboard.", vim.log.levels.INFO)
  end

  local function open_in_split()
    local out = state.last_output
    local q = vim.trim(vim.api.nvim_buf_get_lines(state.prompt_buf, 0, 1, false)[1] or ".")
    push_history(q)
    close_playground()
    vim.cmd("vnew")
    local b = vim.api.nvim_get_current_buf()
    vim.bo[b].buftype = "nofile"
    vim.bo[b].filetype = "json"
    vim.api.nvim_buf_set_lines(b, 0, -1, false, vim.split(out, "\n", { plain = true }))
  end

  local function replace_source()
    local out = state.last_output
    local target = state.src_buf
    local q = vim.trim(vim.api.nvim_buf_get_lines(state.prompt_buf, 0, 1, false)[1] or ".")
    push_history(q)
    close_playground()
    if target and vim.api.nvim_buf_is_valid(target) and vim.bo[target].modifiable then
      vim.api.nvim_buf_set_lines(target, 0, -1, false, vim.split(out, "\n", { plain = true }))
      vim.notify("super-json: Replaced buffer with jq output.", vim.log.levels.INFO)
    end
  end

  for _, b in ipairs({ state.prompt_buf, state.out_buf }) do
    vim.keymap.set("n", "?", function() help_ui.open("jq") end, { buffer = b, silent = true })
    vim.keymap.set("i", "<F1>", function() help_ui.open("jq") end, { buffer = b, silent = true })
    vim.keymap.set("n", "q", close_playground, { buffer = b, silent = true })
    vim.keymap.set("n", "<Esc>", close_playground, { buffer = b, silent = true })
    vim.keymap.set({ "n", "i" }, "<C-y>", yank_output, { buffer = b, silent = true })
    vim.keymap.set({ "n", "i" }, "<C-s>", open_in_split, { buffer = b, silent = true })
    vim.keymap.set({ "n", "i" }, "<C-r>", replace_source, { buffer = b, silent = true })
  end

  vim.keymap.set({ "n", "i" }, "<CR>", function()
    local q = vim.trim(vim.api.nvim_buf_get_lines(state.prompt_buf, 0, 1, false)[1] or ".")
    push_history(q)
    evaluate_now()
  end, { buffer = state.prompt_buf, silent = true })

  vim.keymap.set({ "n", "i" }, "<Tab>", function()
    if state.out_win and vim.api.nvim_win_is_valid(state.out_win) then
      vim.api.nvim_set_current_win(state.out_win)
    end
  end, { buffer = state.prompt_buf, silent = true })

  vim.keymap.set("n", "<Tab>", function()
    if state.prompt_win and vim.api.nvim_win_is_valid(state.prompt_win) then
      vim.api.nvim_set_current_win(state.prompt_win)
    end
  end, { buffer = state.out_buf, silent = true })

  vim.keymap.set("i", "<C-p>", function()
    if history_idx > 1 then
      history_idx = history_idx - 1
      vim.api.nvim_buf_set_lines(state.prompt_buf, 0, -1, false, { history[history_idx] })
      schedule_eval()
    end
  end, { buffer = state.prompt_buf, silent = true })

  vim.keymap.set("i", "<C-n>", function()
    if history_idx < #history then
      history_idx = history_idx + 1
      vim.api.nvim_buf_set_lines(state.prompt_buf, 0, -1, false, { history[history_idx] })
      schedule_eval()
    end
  end, { buffer = state.prompt_buf, silent = true })

  evaluate_now()
  vim.cmd("startinsert!")
  return true
end

M.close = close_playground

return M

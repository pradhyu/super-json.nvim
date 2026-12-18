-- Semantic normalized JSON diff (key-sorted, pretty-printed) against disk or clipboard.

local formatter = require("super_json.core.formatter")

local M = {}

local function normalize_json(text)
  local formatted, err = formatter.format(text, { indent = 2, sort_keys = true })
  if err then
    return nil, err
  end
  return formatted, nil
end

local function open_diff_tab(left_title, left_text, right_title, right_text)
  vim.cmd("tabnew")
  local left_buf = vim.api.nvim_get_current_buf()
  vim.bo[left_buf].buftype = "nofile"
  vim.bo[left_buf].bufhidden = "wipe"
  vim.bo[left_buf].filetype = "json"
  pcall(vim.api.nvim_buf_set_name, left_buf, left_title)
  vim.api.nvim_buf_set_lines(left_buf, 0, -1, false, vim.split(left_text, "\n", { plain = true }))
  vim.bo[left_buf].modifiable = false

  vim.cmd("vnew")
  local right_buf = vim.api.nvim_get_current_buf()
  vim.bo[right_buf].buftype = "nofile"
  vim.bo[right_buf].bufhidden = "wipe"
  vim.bo[right_buf].filetype = "json"
  pcall(vim.api.nvim_buf_set_name, right_buf, right_title)
  vim.api.nvim_buf_set_lines(right_buf, 0, -1, false, vim.split(right_text, "\n", { plain = true }))
  vim.bo[right_buf].modifiable = false

  vim.cmd("windo diffthis")
  for _, b in ipairs({ left_buf, right_buf }) do
    vim.keymap.set("n", "q", "<cmd>tabclose<cr>", { buffer = b, silent = true, desc = "Close JSON diff tab" })
  end
end

---Semantically diff the current JSON buffer against its saved version on disk.
function M.diff_with_disk(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local filepath = vim.api.nvim_buf_get_name(bufnr)
  if filepath == "" or vim.fn.filereadable(filepath) ~= 1 then
    vim.notify("super-json: Buffer has no readable file on disk.", vim.log.levels.WARN)
    return false
  end

  local current_text = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
  local disk_text = table.concat(vim.fn.readfile(filepath), "\n")

  local norm_disk, derr = normalize_json(disk_text)
  if derr then
    vim.notify("super-json: Disk JSON invalid: " .. derr.message, vim.log.levels.ERROR)
    return false
  end
  local norm_cur, cerr = normalize_json(current_text)
  if cerr then
    vim.notify("super-json: Buffer JSON invalid: " .. cerr.message, vim.log.levels.ERROR)
    return false
  end

  if norm_disk == norm_cur then
    vim.notify("super-json: Semantically identical to disk (ignoring key order & whitespace).", vim.log.levels.INFO)
    return true
  end

  local name = vim.fn.fnamemodify(filepath, ":t")
  open_diff_tab("super-json://disk/" .. name, norm_disk, "super-json://buffer/" .. name, norm_cur)
  return true
end

---Semantically diff the current JSON buffer against the system clipboard.
function M.diff_with_clipboard(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local current_text = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
  local clip_text = vim.fn.getreg("+")
  if vim.trim(clip_text) == "" then
    clip_text = vim.fn.getreg('"')
  end
  if vim.trim(clip_text) == "" then
    vim.notify("super-json: Clipboard is empty.", vim.log.levels.WARN)
    return false
  end

  local norm_cur, cerr = normalize_json(current_text)
  if cerr then
    vim.notify("super-json: Buffer JSON invalid: " .. cerr.message, vim.log.levels.ERROR)
    return false
  end
  local norm_clip, clip_err = normalize_json(clip_text)
  if clip_err then
    vim.notify("super-json: Clipboard JSON invalid: " .. clip_err.message, vim.log.levels.ERROR)
    return false
  end

  if norm_cur == norm_clip then
    vim.notify("super-json: Semantically identical to clipboard (ignoring key order & whitespace).", vim.log.levels.INFO)
    return true
  end

  open_diff_tab("super-json://buffer", norm_cur, "super-json://clipboard", norm_clip)
  return true
end

return M

-- Pure-Lua JSON / JSONL / .json.gz / Directory & Glob source loader for DuckDB.
-- Uses Neovim built-in vim.uv.fs_scandir (zero external shell commands).

local config = require("super_json.config")
local engine = require("super_json.core.duckdb.engine")

local M = {}

local DEFAULT_EXTS = {
  json = true,
  jsonl = true,
  ndjson = true,
  ["json.gz"] = true,
  ["jsonl.gz"] = true,
  ["ndjson.gz"] = true,
}

local function matches_json_file(name)
  local lower = name:lower()
  if lower:match("%.json%.gz$") or lower:match("%.jsonl%.gz$") or lower:match("%.ndjson%.gz$") then
    return true
  end
  local ext = lower:match("%.([^%.]+)$")
  return ext ~= nil and DEFAULT_EXTS[ext] == true
end

---Pure-Lua recursive directory scan for JSON/JSONL/NDJSON (including .gz) files.
---@param root_dir string
---@param opts? { max_files?: number, pattern?: string }
---@return string[] files
function M.scan_directory(root_dir, opts)
  opts = opts or {}
  local max_files = opts.max_files or 2000
  local glob_rx = opts.pattern and vim.fn.glob2regpat(opts.pattern) or nil
  local files = {}

  local function walk(dir)
    if #files >= max_files then
      return
    end
    local handle = vim.uv.fs_scandir(dir)
    if not handle then
      return
    end
    while #files < max_files do
      local name, ftype = vim.uv.fs_scandir_next(handle)
      if not name then
        break
      end
      if name:sub(1, 1) ~= "." and name ~= "node_modules" then
        local full = dir .. "/" .. name
        if ftype == "directory" then
          walk(full)
        elseif ftype == "file" or ftype == "link" then
          local ok_match
          if glob_rx then
            ok_match = vim.fn.match(name, glob_rx) >= 0 or vim.fn.match(full, glob_rx) >= 0
          else
            ok_match = matches_json_file(name)
          end
          if ok_match then
            files[#files + 1] = full
          end
        end
      end
    end
  end

  local abs = vim.fn.fnamemodify(root_dir, ":p"):gsub("/+$", "")
  walk(abs)
  table.sort(files)
  return files
end

---Build DuckDB read_json_auto SQL expression for one file, a file list, or a glob.
local function build_read_json_expr(source_spec, opts)
  opts = opts or {}
  local analytics = config.options.analytics or {}
  local args = {}

  if type(source_spec) == "table" then
    local quoted = {}
    for _, f in ipairs(source_spec) do
      quoted[#quoted + 1] = engine.sql_str(f)
    end
    args[#args + 1] = "[" .. table.concat(quoted, ", ") .. "]"
  else
    args[#args + 1] = engine.sql_str(source_spec)
  end

  args[#args + 1] = "maximum_object_size = 134217728"
  if opts.multi_file then
    if analytics.union_by_name ~= false then
      args[#args + 1] = "union_by_name = true"
    end
    if analytics.include_filename ~= false then
      args[#args + 1] = "filename = true"
    end
    if analytics.hive_partitioning ~= false then
      args[#args + 1] = "hive_partitioning = true"
    end
  end

  return "read_json_auto(" .. table.concat(args, ", ") .. ")"
end

---Detect whether raw_data wraps one or more LIST<STRUCT<...>> arrays (e.g. sample-api.json -> claims).
---@param session table
---@param callback fun(info: { row_count: number, columns: table[], array_roots: table[], default_root: string|nil })
function M.detect_roots(session, callback)
  session:query("DESCRIBE raw_data", function(desc_res)
    if desc_res.error or not desc_res.rows then
      callback({ row_count = 0, columns = {}, array_roots = {}, default_root = nil })
      return
    end
    local cols = desc_res.rows
    session:query("SELECT COUNT(*) AS cnt FROM raw_data", function(cnt_res)
      local row_count = 0
      if cnt_res.rows and cnt_res.rows[1] and cnt_res.rows[1].cnt then
        row_count = tonumber(cnt_res.rows[1].cnt) or 0
      end

      local array_roots = {}
      local has_filename = false
      for _, c in ipairs(cols) do
        local cname = c.column_name
        local ctype = tostring(c.column_type or "")
        if cname == "filename" then
          has_filename = true
        elseif ctype:match("^STRUCT%(.+%)%[%]$") or ctype:match("^JSON%[%]$") then
          array_roots[#array_roots + 1] = {
            name = cname,
            column_type = ctype,
            is_struct_list = ctype:match("^STRUCT%(.+%)%[%]$") ~= nil,
          }
        end
      end

      -- If raw_data is a single wrapper object (or small batch of wrapper objects) containing struct arrays,
      -- auto-select the first struct array as default tabular root.
      local default_root = nil
      if #array_roots > 0 and row_count <= 20 then
        local non_meta_cols = 0
        for _, c in ipairs(cols) do
          if c.column_name ~= "filename" and c.column_name ~= "$schema" then
            non_meta_cols = non_meta_cols + 1
          end
        end
        if row_count == 1 or non_meta_cols <= #array_roots + 3 then
          default_root = array_roots[1].name
        end
      end

      callback({
        row_count = row_count,
        columns = cols,
        array_roots = array_roots,
        default_root = default_root,
        has_filename = has_filename,
      })
    end)
  end)
end

---Load a Neovim buffer (saved or unsaved) into DuckDB table `raw_data`.
---@param session table
---@param bufnr number
---@param callback fun(meta: table|nil, err: string|nil)
function M.load_buffer(session, bufnr, callback)
  local filepath = vim.api.nvim_buf_get_name(bufnr)
  local modified = vim.bo[bufnr].modified
  local target_path = filepath
  local label = filepath ~= "" and vim.fn.fnamemodify(filepath, ":t") or "[Buffer]"

  if filepath == "" or modified or vim.fn.filereadable(filepath) ~= 1 then
    local ext = filepath:lower():match("%.jsonl$") and ".jsonl" or ".json"
    local tmp = vim.fn.tempname() .. ext
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    vim.fn.writefile(lines, tmp)
    session:register_temp_file(tmp)
    target_path = tmp
  end

  local expr = build_read_json_expr(target_path, { multi_file = false })
  local sql = "CREATE OR REPLACE TABLE raw_data AS SELECT * FROM " .. expr
  session:query(sql, function(res)
    if res.error then
      callback(nil, res.error)
      return
    end
    M.detect_roots(session, function(info)
      callback({
        kind = "buffer",
        label = label,
        path = target_path,
        file_count = 1,
        multi_file = false,
        elapsed_ms = res.elapsed_ms,
        info = info,
      }, nil)
    end)
  end)
end

---Load a file, directory (recursive *.json/*.jsonl/*.ndjson/*.gz), or glob pattern into DuckDB `raw_data`.
---@param session table
---@param target string
---@param opts? { pattern?: string }
---@param callback fun(meta: table|nil, err: string|nil)
function M.load_path_or_glob(session, target, opts)
  opts = opts or {}
  local callback = opts.callback
  local expanded = vim.fn.expand(target)
  local is_glob = expanded:find("[%*%?%[]") ~= nil

  local source_spec
  local multi_file = false
  local file_count = 1
  local label = target

  if is_glob then
    source_spec = expanded
    multi_file = true
    file_count = -1 -- DuckDB resolves glob directly
    label = vim.fn.fnamemodify(expanded, ":~:.")
  elseif vim.fn.isdirectory(expanded) == 1 then
    local files = M.scan_directory(expanded, { pattern = opts.pattern })
    if #files == 0 then
      callback(nil, "No JSON / JSONL files found in directory: " .. expanded)
      return
    end
    source_spec = files
    multi_file = true
    file_count = #files
    label = string.format("%s (%d file%s)", vim.fn.fnamemodify(expanded, ":t"), #files, #files == 1 and "" or "s")
  elseif vim.fn.filereadable(expanded) == 1 then
    source_spec = vim.fn.fnamemodify(expanded, ":p")
    multi_file = false
    file_count = 1
    label = vim.fn.fnamemodify(expanded, ":t")
  else
    callback(nil, "Path not found: " .. expanded)
    return
  end

  local expr = build_read_json_expr(source_spec, { multi_file = multi_file })
  local sql = "CREATE OR REPLACE TABLE raw_data AS SELECT * FROM " .. expr
  session:query(sql, function(res)
    if res.error then
      callback(nil, res.error)
      return
    end
    M.detect_roots(session, function(info)
      callback({
        kind = multi_file and "folder" or "file",
        label = label,
        path = expanded,
        file_count = file_count,
        multi_file = multi_file,
        elapsed_ms = res.elapsed_ms,
        info = info,
      }, nil)
    end)
  end)
end

return M

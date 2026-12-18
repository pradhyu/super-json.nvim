-- Pure-Lua DuckDB STRUCT flattener, UNNEST drill-down stack, and safe SQL query builders.

local engine = require("super_json.core.duckdb.engine")

local M = {}

---Parse a DuckDB STRUCT(...) type signature into ordered { name, type } fields.
---Handles nested STRUCT(...), LIST types (e.g. VARCHAR[]), and double-quoted identifiers (e.g. "name").
---@param type_str string
---@return table[]|nil fields
function M.parse_struct_fields(type_str)
  local inner = type_str:match("^STRUCT%((.*)%)$")
  if not inner then
    return nil
  end

  local fields = {}
  local len = #inner
  local i = 1

  while i <= len do
    -- Skip whitespace / commas
    while i <= len and inner:sub(i, i):match("[%s,]") do
      i = i + 1
    end
    if i > len then
      break
    end

    -- Read field name (quoted or unquoted)
    local name
    if inner:sub(i, i) == '"' then
      local buf = {}
      i = i + 1
      while i <= len do
        local ch = inner:sub(i, i)
        if ch == '"' then
          if inner:sub(i + 1, i + 1) == '"' then
            buf[#buf + 1] = '"'
            i = i + 2
          else
            i = i + 1
            break
          end
        else
          buf[#buf + 1] = ch
          i = i + 1
        end
      end
      name = table.concat(buf)
    else
      local s, e = inner:find("^[^%s]+", i)
      if not s then
        break
      end
      name = inner:sub(s, e)
      i = e + 1
    end

    -- Skip whitespace before type
    while i <= len and inner:sub(i, i):match("%s") do
      i = i + 1
    end

    -- Read type expression respecting parentheses and quotes
    local t_start = i
    local depth = 0
    local in_q = false
    while i <= len do
      local ch = inner:sub(i, i)
      if ch == '"' then
        in_q = not in_q
      elseif not in_q then
        if ch == "(" then
          depth = depth + 1
        elseif ch == ")" then
          depth = depth - 1
        elseif ch == "," and depth == 0 then
          break
        end
      end
      i = i + 1
    end
    local ftype = vim.trim(inner:sub(t_start, i - 1))
    if name and ftype ~= "" then
      fields[#fields + 1] = { name = name, type = ftype }
    end
  end

  return fields
end

---Classify a DuckDB column type into a short UI badge & numeric flag.
function M.classify_type(dtype)
  local t = tostring(dtype or "VARCHAR"):upper()
  if t:match("%[%]$") then
    return "LIST", false, true
  elseif t:match("^STRUCT%(") then
    return "STRUCT", false, true
  elseif t == "JSON" then
    return "JSON", false, true
  elseif t:match("INT") or t == "HUGEINT" then
    return "INT", true, false
  elseif t:match("DOUBLE") or t:match("FLOAT") or t:match("DECIMAL") or t:match("REAL") then
    return "DBL", true, false
  elseif t:match("BOOL") then
    return "BOOL", false, false
  elseif t:match("DATE") or t:match("TIME") then
    return "TIME", false, false
  else
    return "STR", false, false
  end
end

---Recursively generate SELECT expressions flattening STRUCT columns up to max_depth.
local function expand_columns(cols, max_depth)
  local exprs = {}
  local meta = {}

  local function emit(sql_expr, alias, dtype, depth)
    if dtype:match("^STRUCT%(") and depth < max_depth then
      local fields = M.parse_struct_fields(dtype)
      if fields and #fields > 0 then
        for _, f in ipairs(fields) do
          local child_expr = "(" .. sql_expr .. ")." .. engine.sql_ident(f.name)
          local child_alias = alias .. "." .. f.name
          emit(child_expr, child_alias, f.type, depth + 1)
        end
        return
      end
    end

    local badge, is_num, is_nested = M.classify_type(dtype)
    local final_expr = sql_expr
    if alias == "filename" then
      -- Also surface short filename cleanly
      exprs[#exprs + 1] = "regexp_extract(" .. sql_expr .. ", '[^/\\\\]+$') AS " .. engine.sql_ident("_file")
      meta[#meta + 1] = {
        name = "_file",
        raw_expr = "regexp_extract(" .. sql_expr .. ", '[^/\\\\]+$')",
        dtype = "VARCHAR",
        badge = "FILE",
        is_numeric = false,
        is_nested = false,
      }
      return
    end

    exprs[#exprs + 1] = final_expr .. " AS " .. engine.sql_ident(alias)
    meta[#meta + 1] = {
      name = alias,
      raw_expr = sql_expr,
      dtype = dtype,
      badge = badge,
      is_numeric = is_num,
      is_nested = is_nested,
    }
  end

  for _, c in ipairs(cols) do
    emit(engine.sql_ident(c.column_name), c.column_name, tostring(c.column_type or "VARCHAR"), 0)
  end

  return exprs, meta
end

---Create the active base view (`active_base`) for either `raw_data` or an unnested wrapper array,
---then build `flat_data` up to `flatten_depth`.
---@param session table
---@param opts { root_array?: string|nil, has_filename?: boolean, flatten_depth?: number, custom_sql?: string|nil }
---@param callback fun(view_info: table|nil, err: string|nil)
function M.build_active_views(session, opts, callback)
  opts = opts or {}
  local depth = opts.flatten_depth ~= nil and opts.flatten_depth or 2

  local base_sql
  if opts.custom_sql and opts.custom_sql ~= "" then
    base_sql = "CREATE OR REPLACE VIEW active_base AS " .. opts.custom_sql:gsub(";%s*$", "")
  elseif opts.root_array and opts.root_array ~= "" then
    local col = engine.sql_ident(opts.root_array)
    if opts.has_filename then
      base_sql = string.format(
        "CREATE OR REPLACE VIEW active_base AS SELECT filename, _item.* FROM (SELECT filename, unnest(%s) AS _item FROM raw_data)",
        col
      )
    else
      base_sql = string.format(
        "CREATE OR REPLACE VIEW active_base AS SELECT _item.* FROM (SELECT unnest(%s) AS _item FROM raw_data)",
        col
      )
    end
  else
    base_sql = "CREATE OR REPLACE VIEW active_base AS SELECT * FROM raw_data"
  end

  session:query(base_sql, function(r1)
    if r1.error then
      callback(nil, r1.error)
      return
    end
    session:query("DESCRIBE active_base", function(desc)
      if desc.error or not desc.rows then
        callback(nil, desc.error or "Failed to describe active_base")
        return
      end
      local exprs, col_meta = expand_columns(desc.rows, depth)
      if #exprs == 0 then
        callback(nil, "Dataset contains no columns")
        return
      end
      local src_flat_sql = "CREATE OR REPLACE VIEW source_flat AS SELECT " .. table.concat(exprs, ", ") .. " FROM active_base"
      session:query(src_flat_sql, function(r_src)
        if r_src.error then
          callback(nil, r_src.error)
          return
        end
        local flat_sql = "CREATE OR REPLACE VIEW flat_data AS SELECT * FROM source_flat"
        session:query(flat_sql, function(r2)
          if r2.error then
            callback(nil, r2.error)
            return
          end
          session:query("SELECT COUNT(*) AS cnt FROM flat_data", function(cnt)
            local total = (cnt.rows and cnt.rows[1] and tonumber(cnt.rows[1].cnt)) or 0
            callback({
              view_name = "flat_data",
              columns = col_meta,
              total_rows = total,
              flatten_depth = depth,
              root_array = opts.root_array,
            }, nil)
          end)
        end)
      end)
    end)
  end)
end

---Build a WHERE clause from active column filters and global grep.
---@param filters table<string, table> col_name -> { op, value, values }
---@param grep string|nil
---@param columns table[]
---@return string where_sql (empty string or "WHERE ...")
function M.build_where(filters, grep, columns)
  local clauses = {}

  local col_map = {}
  for _, c in ipairs(columns or {}) do
    col_map[c.name] = c
  end

  for col_name, flt in pairs(filters or {}) do
    local col = engine.sql_ident(col_name)
    local cinfo = col_map[col_name]
    local is_num = cinfo and cinfo.is_numeric

    if flt.op == "in" and type(flt.values) == "table" and #flt.values > 0 then
      local parts = {}
      local has_null = false
      for _, v in ipairs(flt.values) do
        if v == vim.NIL or v == nil or v == "__NULL__" then
          has_null = true
        else
          parts[#parts + 1] = engine.sql_str(tostring(v))
        end
      end
      local sub = {}
      if #parts > 0 then
        sub[#sub + 1] = string.format("CAST(%s AS VARCHAR) IN (%s)", col, table.concat(parts, ", "))
      end
      if has_null then
        sub[#sub + 1] = col .. " IS NULL"
      end
      if #sub > 0 then
        clauses[#clauses + 1] = "(" .. table.concat(sub, " OR ") .. ")"
      end
    elseif flt.op == "is_null" then
      clauses[#clauses + 1] = col .. " IS NULL"
    elseif flt.op == "not_null" then
      clauses[#clauses + 1] = col .. " IS NOT NULL"
    elseif flt.op == "=" then
      if flt.value == nil or flt.value == vim.NIL then
        clauses[#clauses + 1] = col .. " IS NULL"
      elseif is_num and tonumber(flt.value) then
        clauses[#clauses + 1] = string.format("%s = %s", col, tostring(tonumber(flt.value)))
      else
        clauses[#clauses + 1] = string.format("CAST(%s AS VARCHAR) = %s", col, engine.sql_str(tostring(flt.value)))
      end
    elseif flt.op == "!=" then
      if flt.value == nil or flt.value == vim.NIL then
        clauses[#clauses + 1] = col .. " IS NOT NULL"
      elseif is_num and tonumber(flt.value) then
        clauses[#clauses + 1] = string.format("(%s IS NULL OR %s != %s)", col, col, tostring(tonumber(flt.value)))
      else
        clauses[#clauses + 1] = string.format("(%s IS NULL OR CAST(%s AS VARCHAR) != %s)", col, col, engine.sql_str(tostring(flt.value)))
      end
    elseif flt.op == ">" or flt.op == ">=" or flt.op == "<" or flt.op == "<=" then
      local num = tonumber(flt.value)
      if num then
        clauses[#clauses + 1] = string.format("TRY_CAST(%s AS DOUBLE) %s %s", col, flt.op, tostring(num))
      else
        clauses[#clauses + 1] = string.format("CAST(%s AS VARCHAR) %s %s", col, flt.op, engine.sql_str(tostring(flt.value)))
      end
    elseif flt.op == "contains" then
      clauses[#clauses + 1] = string.format("CAST(%s AS VARCHAR) ILIKE %s", col, engine.sql_str("%" .. tostring(flt.value) .. "%"))
    elseif flt.op == "regex" then
      clauses[#clauses + 1] = string.format("regexp_matches(COALESCE(CAST(%s AS VARCHAR), ''), %s)", col, engine.sql_str(tostring(flt.value)))
    end
  end

  if grep and vim.trim(grep) ~= "" and columns and #columns > 0 then
    local cast_cols = {}
    for _, c in ipairs(columns) do
      cast_cols[#cast_cols + 1] = "COALESCE(CAST(" .. engine.sql_ident(c.name) .. " AS VARCHAR), '')"
    end
    local concat_expr = "CONCAT_WS(' ', " .. table.concat(cast_cols, ", ") .. ")"
    clauses[#clauses + 1] = string.format("(%s ILIKE %s)", concat_expr, engine.sql_str("%" .. vim.trim(grep) .. "%"))
  end

  if #clauses == 0 then
    return ""
  end
  return "WHERE " .. table.concat(clauses, " AND ")
end

---Parse a quick user filter expression like `> 100`, `!= foo`, `~ ^CL-`, `null`, `!null`, or plain substring.
function M.parse_filter_expr(input)
  local s = vim.trim(input or "")
  if s == "" then
    return nil
  end
  local lower = s:lower()
  if lower == "null" or lower == "is null" then
    return { op = "is_null" }
  elseif lower == "!null" or lower == "not null" or lower == "is not null" then
    return { op = "not_null" }
  end
  local op, rest = s:match("^([><=!~]+)%s*(.+)$")
  if op and rest then
    if op == "==" then
      return { op = "=", value = rest }
    elseif op == "=" or op == "!=" or op == ">" or op == ">=" or op == "<" or op == "<=" then
      return { op = op, value = rest }
    elseif op == "~" then
      return { op = "regex", value = rest }
    end
  end
  return { op = "contains", value = s }
end

---Build the current human-readable DuckDB SQL reflecting active filters, grep, and sort.
function M.current_query_sql(state)
  local where_sql = M.build_where(state.filters, state.grep, state.columns)
  local order_sql = ""
  if state.sort_col and state.sort_col ~= "" then
    order_sql = string.format("ORDER BY %s %s", engine.sql_ident(state.sort_col), state.sort_dir == "DESC" and "DESC" or "ASC")
  end
  local parts = { "SELECT * FROM flat_data" }
  if where_sql ~= "" then
    parts[#parts + 1] = where_sql
  end
  if order_sql ~= "" then
    parts[#parts + 1] = order_sql
  end
  return table.concat(parts, "\n")
end

---Normalize inline SQL or shorthand filter expressions (e.g. `patient.state = 'FL'` or `patient.state=FL`)
---into a cycle-free DuckDB query reading from `source_flat` (or `raw_data`).
---@param input string
---@param columns table[]
---@return string normalized_sql
function M.normalize_inline_sql(input, columns)
  local sql = vim.trim((input or ""):gsub(";%s*$", ""))
  if sql == "" then
    return "SELECT * FROM source_flat"
  end

  -- Check if user wrote a shorthand WHERE predicate instead of a full SELECT/WITH/PIVOT/SUMMARIZE/FROM query
  local upper = sql:upper()
  local is_full_sql = upper:match("^SELECT%s")
    or upper:match("^WITH%s")
    or upper:match("^FROM%s")
    or upper:match("^PIVOT%s")
    or upper:match("^UNPIVOT%s")
    or upper:match("^SUMMARIZE%s")

  local targets_raw = sql:lower():find("from%s+raw_data") ~= nil

  -- Auto-quote known dotted column names (e.g. patient.state -> "patient.state") when not querying raw_data
  if not targets_raw and columns then
    -- Sort longest column names first so longer prefixes match first
    local dotted = {}
    for _, c in ipairs(columns) do
      if c.name:find(".", 1, true) then
        dotted[#dotted + 1] = c.name
      end
    end
    table.sort(dotted, function(a, b) return #a > #b end)
    for _, cname in ipairs(dotted) do
      local escaped = vim.pesc(cname)
      -- Quote unquoted occurrences (not already preceded by ")
      sql = sql:gsub('([^"%w_%.])' .. escaped .. '([^"%w_%.])', '%1"' .. cname .. '"%2')
      sql = sql:gsub('^' .. escaped .. '([^"%w_%.])', '"' .. cname .. '"%1')
      sql = sql:gsub('([^"%w_%.])' .. escaped .. '$', '%1"' .. cname .. '"')
    end
  end

  if not is_full_sql then
    -- Handle ultra-short `col=VAL` or `col!=VAL` with unquoted string value (e.g. `patient.state=FL`)
    sql = sql:gsub('("?[A-Za-z_][A-Za-z0-9_%.]*"?)%s*([=!]=?)%s*([A-Za-z][A-Za-z0-9_%-]*)', function(lhs, op, rhs)
      local ru = rhs:upper()
      if ru == "NULL" or ru == "TRUE" or ru == "FALSE" or ru == "AND" or ru == "OR" then
        return lhs .. " " .. (op == "==" and "=" or op) .. " " .. rhs
      end
      return lhs .. " " .. (op == "==" and "=" or op) .. " " .. engine.sql_str(rhs)
    end)
    sql = "SELECT * FROM source_flat WHERE " .. sql
  else
    -- Map FROM flat_data -> FROM source_flat so updating flat_data never creates a circular view
    sql = sql:gsub("([Ff][Rr][Oo][Mm]%s+)[Ff][Ll][Aa][Tt]_[Dd][Aa][Tt][Aa]([^%w_])", "%1source_flat%2")
    sql = sql:gsub("([Ff][Rr][Oo][Mm]%s+)[Ff][Ll][Aa][Tt]_[Dd][Aa][Tt][Aa]$", "%1source_flat")
    sql = sql:gsub("([Jj][Oo][Ii][Nn]%s+)[Ff][Ll][Aa][Tt]_[Dd][Aa][Tt][Aa]([^%w_])", "%1source_flat%2")
    sql = sql:gsub("([Jj][Oo][Ii][Nn]%s+)[Ff][Ll][Aa][Tt]_[Dd][Aa][Tt][Aa]$", "%1source_flat")
  end

  return sql
end

---Apply an inline DuckDB SQL query directly onto `flat_data` and return updated column metadata + row count.
function M.apply_inline_sql(session, raw_input, source_columns, callback)
  local norm = M.normalize_inline_sql(raw_input, source_columns)
  local create_sql = "CREATE OR REPLACE VIEW flat_data AS " .. norm
  session:query(create_sql, function(r1)
    if r1.error then
      callback(nil, r1.error)
      return
    end
    session:query("DESCRIBE flat_data", function(desc)
      if desc.error or not desc.rows then
        callback(nil, desc.error or "Failed to describe query result")
        return
      end
      local col_meta = {}
      for _, c in ipairs(desc.rows) do
        local badge, is_num, is_nested = M.classify_type(c.column_type)
        col_meta[#col_meta + 1] = {
          name = c.column_name,
          raw_expr = engine.sql_ident(c.column_name),
          dtype = tostring(c.column_type or "VARCHAR"),
          badge = c.column_name == "_file" and "FILE" or badge,
          is_numeric = is_num,
          is_nested = is_nested,
        }
      end
      session:query("SELECT COUNT(*) AS cnt FROM flat_data", function(cnt)
        local total = (cnt.rows and cnt.rows[1] and tonumber(cnt.rows[1].cnt)) or 0
        callback({
          columns = col_meta,
          total_rows = total,
          elapsed_ms = (r1.elapsed_ms or 0) + (cnt.elapsed_ms or 0),
          executed_sql = norm,
        }, nil)
      end)
    end)
  end)
end

---Fetch a paginated slice of rows plus filtered count from `flat_data`.
function M.query_page(session, state, callback)
  local where_sql = M.build_where(state.filters, state.grep, state.columns)
  local order_sql = ""
  if state.sort_col and state.sort_col ~= "" then
    local dir = (state.sort_dir == "DESC") and "DESC" or "ASC"
    order_sql = string.format("ORDER BY %s %s NULLS LAST", engine.sql_ident(state.sort_col), dir)
  end

  local limit = state.page_size or 30
  local offset = math.max(0, (state.top_row or 1) - 1)

  -- Cast nested LIST/STRUCT columns via to_json so every cell decodes deterministically
  local select_cols = {}
  for _, c in ipairs(state.columns) do
    local id = engine.sql_ident(c.name)
    if c.is_nested then
      select_cols[#select_cols + 1] = string.format("to_json(%s) AS %s", id, id)
    else
      select_cols[#select_cols + 1] = id
    end
  end

  local count_sql = "SELECT COUNT(*) AS cnt FROM flat_data " .. where_sql
  local page_sql = string.format(
    "SELECT %s FROM flat_data %s %s LIMIT %d OFFSET %d",
    table.concat(select_cols, ", "),
    where_sql,
    order_sql,
    limit,
    offset
  )

  session:query(count_sql, function(cnt_res)
    if cnt_res.error then
      callback(nil, cnt_res.error)
      return
    end
    local filtered_rows = (cnt_res.rows and cnt_res.rows[1] and tonumber(cnt_res.rows[1].cnt)) or 0
    session:query(page_sql, function(page_res)
      if page_res.error then
        callback(nil, page_res.error)
        return
      end
      callback({
        rows = page_res.rows or {},
        filtered_rows = filtered_rows,
        elapsed_ms = (cnt_res.elapsed_ms or 0) + (page_res.elapsed_ms or 0),
      }, nil)
    end)
  end)
end

---Compute footer summary stats for the active column (respecting active filters).
function M.column_stats(session, col_meta, state, callback)
  local where_sql = M.build_where(state.filters, state.grep, state.columns)
  local col = engine.sql_ident(col_meta.name)
  local sql
  if col_meta.is_numeric then
    sql = string.format([[
      SELECT
        COUNT(*) AS total,
        COUNT(%s) AS non_null,
        COUNT(DISTINCT %s) AS distinct_cnt,
        SUM(%s) AS sum_val,
        AVG(%s) AS avg_val,
        MEDIAN(%s) AS med_val,
        MIN(%s) AS min_val,
        MAX(%s) AS max_val
      FROM flat_data %s
    ]], col, col, col, col, col, col, col, where_sql)
  else
    sql = string.format([[
      SELECT
        COUNT(*) AS total,
        COUNT(%s) AS non_null,
        COUNT(DISTINCT CAST(%s AS VARCHAR)) AS distinct_cnt
      FROM flat_data %s
    ]], col, col, where_sql)
  end

  session:query(sql, function(res)
    if res.error or not res.rows or not res.rows[1] then
      callback(nil, res.error)
      return
    end
    callback(res.rows[1], nil)
  end)
end

---Compute top distinct value frequencies (GROUP BY) for a column.
function M.value_frequencies(session, col_meta, state, limit, callback)
  local where_sql = M.build_where(state.filters, state.grep, state.columns)
  local col = engine.sql_ident(col_meta.name)
  local val_expr = col_meta.is_nested and ("to_json(" .. col .. ")") or ("CAST(" .. col .. " AS VARCHAR)")
  local sql = string.format([[
    SELECT
      %s AS val,
      COUNT(*) AS cnt
    FROM flat_data %s
    GROUP BY 1
    ORDER BY cnt DESC, val ASC NULLS LAST
    LIMIT %d
  ]], val_expr, where_sql, limit or 100)

  session:query(sql, function(res)
    if res.error then
      callback(nil, res.error)
      return
    end
    callback(res.rows or {}, nil)
  end)
end

---Run DuckDB native SUMMARIZE on the currently filtered `flat_data` view.
function M.summarize(session, state, callback)
  local where_sql = M.build_where(state.filters, state.grep, state.columns)
  local sql = "SUMMARIZE SELECT * FROM flat_data " .. where_sql
  session:query(sql, function(res)
    if res.error then
      callback(nil, res.error)
      return
    end
    callback(res.rows or {}, nil, res.elapsed_ms)
  end)
end

---Export currently filtered/sorted `flat_data` via DuckDB COPY TO (csv, parquet, json).
function M.export(session, format, out_path, state, callback)
  local where_sql = M.build_where(state.filters, state.grep, state.columns)
  local order_sql = ""
  if state.sort_col and state.sort_col ~= "" then
    order_sql = string.format("ORDER BY %s %s NULLS LAST", engine.sql_ident(state.sort_col), state.sort_dir == "DESC" and "DESC" or "ASC")
  end
  local fmt = (format or "csv"):lower()
  local copy_opts
  if fmt == "parquet" then
    copy_opts = "(FORMAT PARQUET)"
  elseif fmt == "json" then
    copy_opts = "(FORMAT JSON, ARRAY true)"
  else
    copy_opts = "(FORMAT CSV, HEADER true)"
  end
  local sql = string.format(
    "COPY (SELECT * FROM flat_data %s %s) TO %s %s",
    where_sql,
    order_sql,
    engine.sql_str(out_path),
    copy_opts
  )
  session:query(sql, function(res)
    if res.error then
      callback(false, res.error)
      return
    end
    callback(true, nil, res.elapsed_ms)
  end)
end

return M

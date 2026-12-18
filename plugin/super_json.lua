if vim.g.loaded_super_json then
  return
end
vim.g.loaded_super_json = true

local SUBCOMMANDS = {
  "hub",
  "tree",
  "table",
  "dir",
  "glob",
  "profile",
  "sql",
  "export",
  "jq",
  "md",
  "md_live",
  "format",
  "minify",
  "sort",
  "validate",
  "schema",
  "path",
  "jq_path",
  "diff",
  "diff_clipboard",
  "escape",
  "unescape",
  "inspect",
  "breadcrumb",
  "rainbow",
  "zebra",
  "help",
  "reload",
}

local function ensure_init()
  local sj = require("super_json")
  if not sj._initialized then
    sj.setup()
  end
  return sj
end

vim.api.nvim_create_user_command("SuperJson", function(cmd)
  local sj = ensure_init()
  local args = cmd.fargs
  local sub = args[1] or "hub"
  local rest = table.concat(vim.list_slice(args, 2), " ")

  if sub == "hub" then
    sj.hub()
  elseif sub == "tree" then
    sj.tree()
  elseif sub == "table" or sub == "csv" then
    sj.table(rest ~= "" and rest or nil)
  elseif sub == "dir" or sub == "glob" or sub == "folder" then
    sj.dir(args[2], args[3])
  elseif sub == "profile" or sub == "summarize" then
    sj.profile()
  elseif sub == "sql" or sub == "duckdb" then
    sj.sql(rest ~= "" and rest or nil)
  elseif sub == "export" or sub == "to_csv" then
    sj.export(args[2] or "csv", args[3])
  elseif sub == "jq" then
    sj.jq(rest ~= "" and rest or nil)
  elseif sub == "md" or sub == "markdown" then
    sj.md_convert()
  elseif sub == "md_live" or sub == "md_preview" then
    sj.md_live()
  elseif sub == "format" or sub == "fmt" then
    sj.format()
  elseif sub == "minify" or sub == "compact" then
    sj.minify()
  elseif sub == "sort" or sub == "sort_keys" then
    sj.sort_keys()
  elseif sub == "validate" then
    sj.validate(rest ~= "" and rest or nil)
  elseif sub == "schema" then
    if rest ~= "" then
      sj.validate(rest)
    else
      sj.validate_schema_prompt()
    end
  elseif sub == "path" or sub == "jsonpath" then
    sj.yank_path(false)
  elseif sub == "jq_path" then
    sj.yank_path(true)
  elseif sub == "diff" then
    sj.diff_disk()
  elseif sub == "diff_clipboard" then
    sj.diff_clipboard()
  elseif sub == "escape" then
    sj.escape()
  elseif sub == "unescape" then
    sj.unescape()
  elseif sub == "inspect" or sub == "hud" then
    sj.inspect()
  elseif sub == "breadcrumb" then
    sj.breadcrumb_toggle()
  elseif sub == "rainbow" then
    sj.toggle_rainbow()
  elseif sub == "zebra" or sub == "zebra_rows" then
    sj.toggle_zebra_rows()
  elseif sub == "help" then
    sj.help(args[2])
  elseif sub == "reload" then
    sj.reload()
  else
    vim.notify("super-json: Unknown subcommand '" .. sub .. "'. Try :SuperJson hub", vim.log.levels.WARN)
  end
end, {
  nargs = "*",
  desc = "SuperJson Workbench & Markdown-to-JSON",
  complete = function(arglead, cmdline)
    local parts = vim.split(cmdline, "%s+", { trimempty = true })
    if #parts <= 2 then
      return vim.tbl_filter(function(item)
        return item:find("^" .. vim.pesc(arglead)) ~= nil
      end, SUBCOMMANDS)
    end
    if parts[2] == "validate" or parts[2] == "schema" or parts[2] == "table" or parts[2] == "dir" or parts[2] == "glob" then
      return vim.fn.getcompletion(arglead, "file")
    end
    if parts[2] == "export" and #parts == 3 then
      return { "csv", "parquet", "json" }
    end
    if parts[2] == "help" and #parts == 3 then
      return { "table", "sql", "autofilter", "tree", "jq", "markdown", "global" }
    end
    return {}
  end,
})

vim.api.nvim_create_user_command("SuperJsonReload", function()
  require("super_json").reload()
end, { desc = "Hot-reload super-json.nvim" })

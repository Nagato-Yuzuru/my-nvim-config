-- oxfmt 按 --stdin-filepath 的后缀选 parser，看不到 filetype。这里在后缀与
-- filetype 对不上时补一个规范后缀；目录不变，所以仍能找到项目配置。

local M = {}

-- ft → { 规范后缀, 原样放行的后缀... }。不必穷举：漏了只是多补一次后缀。
-- 例外是补后缀会换 parser 的情况，如 jsonc 下的 tsconfig.json，故放行 json。
local EXTS = {
	javascript = { "js", "mjs", "cjs" },
	javascriptreact = { "jsx" },
	typescript = { "ts", "mts", "cts" },
	typescriptreact = { "tsx" },
	json = { "json", "json5" },
	jsonc = { "jsonc", "json" },
	yaml = { "yaml", "yml" },
	markdown = { "md", "markdown" },
	toml = { "toml" },
}

---@param filename string buffer 路径（可为空：未命名 buffer）
---@param ft string buffer filetype
---@return string 传给 --stdin-filepath 的路径
function M.stdin_filepath(filename, ft)
	local exts = EXTS[ft]
	if not exts then
		return filename
	end
	local ext = filename:match("%.([^./]+)$")
	if ext and vim.list_contains(exts, ext:lower()) then
		return filename
	end
	return (filename ~= "" and filename or "stdin") .. "." .. exts[1]
end

return M

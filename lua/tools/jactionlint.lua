-- jactionlint（jdx/jactionlint，actionlint 的 fork）的 nvim-lint linter 定义 + 适用
-- 文件判定 + 安装提示。运行时门控在 plugins/lint/nvim-lint.lua 的 conditional_linters。
--
-- 为什么自持 linter 定义：nvim-lint 内置的 actionlint adapter 传 actionlint 1 的单横线
-- 参数（-format / -stdin-filename），jactionlint 一律 exit 2 拒绝。
--
-- profile 不在这里定：不传 --profile（命令行会压过仓库的 .github/jactionlint.yaml）。
-- 仓库配置优先；仓库无配置时落到用户级 ~/.config/jactionlint/jactionlint.yaml
-- （chezmoi 管理，profile: correctness）。--stdin-filename 传 buffer 绝对路径，
-- jactionlint 才能从磁盘路径向上找到仓库和配置。
--
-- 不在 Mason registry：由 mise 全局装（chezmoi 的 mise conf.d），缺失时只提示命令。
--
-- 输出契约（https://jactionlint.jdx.dev/hooks#the-contract）：跑完的一次 lint 在
-- stdout 恰好打一行 JSON 数组（干净时 `[]`），exit 0/1；失败（坏配置 / 坏参数）
-- exit 2/3、stdout 为空、原因在 stderr。stream = "both" 让 nvim-lint 把 stdout 和
-- stderr 依次拼接交给 parser：首行是 JSON 就解析它，stderr 的 note 丢弃；首行不是
-- JSON 就 error，nvim-lint 把整段输出（含 stderr 原因）报成一条 ERROR 诊断，而不是
-- 静默零诊断。

local M = {}

M.BIN = "jactionlint"
M.INSTALL_HINT = "mise use -g jactionlint"

-- jactionlint 按文件名判类型（契约表 "File type"），这里只收它能识别的 YAML：
-- workflow、composite action、Dependabot 配置。
---@param path string buffer 的绝对路径
---@return boolean
function M.is_target(path)
	local p = "/" .. path
	return p:match("/%.github/workflows/.+%.ya?ml$") ~= nil
		or p:match("/action%.ya?ml$") ~= nil
		or p:match("/%.github/dependabot%.ya?ml$") ~= nil
end

local SEVERITY = {
	error = vim.diagnostic.severity.ERROR,
	warn = vim.diagnostic.severity.WARN,
	info = vim.diagnostic.severity.INFO,
}

-- jactionlint 的列是 1-based Unicode code point；诊断要 0-based 字节列。
---@param line string
---@param cp integer 0-based code point 下标
---@return integer
local function byte_col(line, cp)
	return vim.str_byteindex(line, "utf-32", math.min(cp, vim.str_utfindex(line, "utf-32")), false)
end

---@param output string stdout（单行 JSON 数组）后接 stderr
---@param bufnr integer
---@return vim.Diagnostic[]
function M.parser(output, bufnr)
	local first = output:match("^[^\n]*")
	if first:sub(1, 1) ~= "[" then
		error("jactionlint produced no findings JSON:\n" .. output, 0)
	end
	local diags = {}
	for _, f in ipairs(vim.json.decode(first)) do
		local lnum = f.line - 1
		local text = vim.api.nvim_buf_get_lines(bufnr, lnum, lnum + 1, false)[1] or ""
		-- end_column 在 JSON 里是闭区间且只描述首行（多行区域也是），故 end_lnum = lnum。
		table.insert(diags, {
			lnum = lnum,
			end_lnum = lnum,
			col = byte_col(text, f.column - 1),
			end_col = byte_col(text, f.end_column),
			severity = assert(SEVERITY[f.severity], "unhandled jactionlint severity: " .. tostring(f.severity)),
			source = "jactionlint",
			code = f.id,
			message = f.message,
			user_data = { jactionlint = { doc_url = f.doc_url } },
		})
	end
	return diags
end

---@type lint.Linter
M.linter = {
	name = "jactionlint",
	cmd = M.BIN,
	stdin = true,
	args = {
		"--format",
		"json",
		"--no-color",
		"--stdin-filename",
		function() return vim.api.nvim_buf_get_name(0) end,
		"-",
	},
	stream = "both",
	-- exit 1 = 有 error 级 finding，属正常；失败由 parser 从输出形状识别（见文件头）
	ignore_exitcode = true,
	parser = M.parser,
}

return M

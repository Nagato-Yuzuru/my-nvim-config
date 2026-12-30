-- deadnix（未使用的 Nix 绑定）的 nvim-lint linter 定义 + 安装提示。运行时门控在
-- plugins/lint/nvim-lint.lua 的 conditional_linters。
--
-- 自持 parser：nvim-lint 内置的 deadnix adapter 遇到语法错误会崩——那类条目只有
-- message、没有 line/column；它的 end_col 也多算一列。
--
-- 不在 Mason registry，缺失时只提示命令。

local M = {}

M.BIN = "deadnix"
M.INSTALL_HINT = "cargo install deadnix"

---@param output string 每个有发现的文件一行 JSON；干净时为空
---@return vim.Diagnostic[]
function M.parser(output)
	if output == "" then
		return {}
	end
	local diags = {}
	for _, r in ipairs(vim.json.decode(output).results) do
		-- 没有位置的条目是语法错误，statix 会带位置报同一处。
		if r.line then
			local lnum = r.line - 1
			table.insert(diags, {
				lnum = lnum,
				end_lnum = lnum,
				-- 1-based 字节列，endColumn 是开区间
				col = r.column - 1,
				end_col = r.endColumn - 1,
				severity = vim.diagnostic.severity.WARN,
				source = "deadnix",
				message = r.message,
			})
		end
	end
	return diags
end

---@type lint.Linter
M.linter = {
	name = "deadnix",
	cmd = M.BIN,
	stdin = false, -- deadnix 没有 stdin 模式，读磁盘文件
	append_fname = true,
	args = { "--output-format=json" },
	stream = "stdout",
	parser = M.parser,
}

return M

-- lua/tools/deadnix.lua 的 parser：deadnix 1.3 JSON → diagnostics。输入形状取自真实输出。

local T = MiniTest.new_set()
local eq = MiniTest.expect.equality

---@param results table[]
local function parse(results)
	return require("tools.deadnix").parser(vim.json.encode({ file = "x.nix", results = results }) .. "\n")
end

T["clean run: empty output gives no diagnostics"] = function() eq(require("tools.deadnix").parser(""), {}) end

T["maps the unused name's exact range"] = function()
	local d = parse({ { line = 1, column = 3, endColumn = 9, message = "Unused lambda pattern: config" } })
	eq(#d, 1)
	eq(
		{ d[1].lnum, d[1].end_lnum, d[1].col, d[1].end_col, d[1].severity, d[1].source, d[1].message },
		{ 0, 0, 2, 8, vim.diagnostic.severity.WARN, "deadnix", "Unused lambda pattern: config" }
	)
end

T["syntax errors carry no position and are skipped"] = function()
	eq(parse({ { message = "unexpected end of file" } }), {})
end

return T

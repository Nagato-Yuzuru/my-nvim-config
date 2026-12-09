-- lua/tools/jactionlint.lua 的边界测试：M.is_target（路径 → 是否交给 jactionlint）与
-- M.parser（stdout JSON 行 + stderr → diagnostics）。parser 的输入形状取自
-- jactionlint 2.7 的真实输出：单行 JSON 数组、1-based code point 列、end_column 闭区间。

local H = require("tests.helpers")
local child, hooks = H.new_child()

local pre_restart = hooks.pre_case
hooks.pre_case = function()
	pre_restart()
	child.lua([[
		JL = require("tools.jactionlint")
		function SETUP_BUF(lines)
			BUF = vim.api.nvim_create_buf(true, false)
			vim.api.nvim_buf_set_lines(BUF, 0, -1, false, lines)
		end
		function FINDING(over)
			return vim.tbl_extend("force", {
				message = "msg",
				filepath = "/repo/.github/workflows/ci.yml",
				line = 1,
				column = 1,
				end_line = 1,
				end_column = 2,
				kind = "k",
				id = "rule-id",
				severity = "error",
				doc_url = "https://jactionlint.jdx.dev/rules#rule-id",
			}, over or {})
		end
		function PARSE(findings, stderr)
			return JL.parser(vim.json.encode(findings) .. "\n" .. (stderr or ""), BUF)
		end
	]])
end

local T = MiniTest.new_set({ hooks = hooks })
local eq = MiniTest.expect.equality

-- ============================================================ is_target
T["is_target"] = MiniTest.new_set({
	parametrize = {
		{ "/r/.github/workflows/ci.yml", true },
		{ "/r/.github/workflows/ci.yaml", true },
		{ "/r/.github/workflows/sub/ci.yml", true },
		{ "/r/.github/actions/setup/action.yml", true },
		{ "/r/action.yaml", true },
		{ "/r/.github/dependabot.yml", true },
		{ "/r/.github/dependabot.yaml", true },
		{ "/r/config.yml", false },
		{ "/r/.github/workflows/README.md", false },
		{ "/r/my-action.yml", false },
		{ "/r/dependabot.yml", false },
		{ "", false },
	},
})

T["is_target"]["classifies path"] = function(path, want) eq(child.lua_get("JL.is_target(...)", { path }), want) end

-- ============================================================ parser
T["parser"] = MiniTest.new_set()

T["parser"]["clean run: [] gives no diagnostics"] = function()
	child.lua([[SETUP_BUF({ "on: push" }); DIAGS = PARSE({})]])
	eq(child.lua_get("DIAGS"), {})
end

T["parser"]["maps position, severity, rule id and doc url"] = function()
	child.lua([[
		SETUP_BUF({ "on: push", "jobs:", "  test:" })
		DIAGS = PARSE({
			FINDING({ line = 3, column = 3, end_column = 6, severity = "warn", id = "missing-timeout", message = "no timeout",
				doc_url = "https://jactionlint.jdx.dev/rules#missing-timeout" }),
			FINDING({ severity = "info" }),
		})
	]])
	local d = child.lua_get("DIAGS[1]")
	eq(
		{ d.lnum, d.end_lnum, d.col, d.end_col, d.severity, d.source, d.code, d.message },
		{ 2, 2, 2, 6, vim.diagnostic.severity.WARN, "jactionlint", "missing-timeout", "no timeout" }
	)
	eq(d.user_data.jactionlint.doc_url, "https://jactionlint.jdx.dev/rules#missing-timeout")
	eq(child.lua_get("DIAGS[2].severity"), vim.diagnostic.severity.INFO)
end

T["parser"]["code point columns become byte columns"] = function()
	-- `      - run: echo "日本${{ github.nope }}"`：jactionlint 报 column 26..36（code point），
	-- 两个 3 字节汉字让字节列各后移 4。
	child.lua([[
		SETUP_BUF({ '      - run: echo "日本${{ github.nope }}"' })
		DIAGS = PARSE({ FINDING({ column = 26, end_column = 36 }) })
	]])
	eq(child.lua_get("{ DIAGS[1].col, DIAGS[1].end_col }"), { 29, 40 })
end

T["parser"]["end_column past line end clamps"] = function()
	child.lua([[SETUP_BUF({ "on:" }); DIAGS = PARSE({ FINDING({ column = 1, end_column = 99 }) })]])
	eq(child.lua_get("DIAGS[1].end_col"), 3)
end

T["parser"]["stderr note after JSON is ignored"] = function()
	child.lua([[
		SETUP_BUF({ "on: push" })
		DIAGS = PARSE({ FINDING() }, 'note: config file ".github/actionlint.yaml" was read as a jactionlint config.\n')
	]])
	eq(child.lua_get("#DIAGS"), 1)
end

T["parser"]["no JSON (failed run) errors with stderr reason"] = function()
	child.lua([[
		SETUP_BUF({ "on: push" })
		OK, ERR = pcall(JL.parser, 'could not parse config file "x": unknown key\n', BUF)
	]])
	eq(child.lua_get("OK"), false)
	MiniTest.expect.no_equality(child.lua_get("ERR"):find("unknown key", 1, true), nil)
end

T["parser"]["unknown severity fails loudly"] = function()
	child.lua([[
		SETUP_BUF({ "on: push" })
		OK = pcall(PARSE, { FINDING({ severity = "fatal" }) })
	]])
	eq(child.lua_get("OK"), false)
end

return T

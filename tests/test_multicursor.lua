-- lua/tools/multicursor.lua 的端到端行为测试（Neovim 0.13 原生 nvim.multicursor）。
-- 全程通过 child.type_keys 走真实主循环与 CmdAtom 广播，覆盖词匹配、Visual 子串/单字符/
-- UTF-8、跳过/回退、全选同行多命中、跨短行纵列克隆与反向收缩、自由光标与旋转（含 ]C/[C
-- 碰撞隔离）、以及 <Esc> 清理与透传。

local H = require("tests.helpers")
local child, hooks = H.new_child()

local pre_restart = hooks.pre_case
hooks.pre_case = function()
	pre_restart()
	child.lua([[
		MC = require("tools.multicursor")
		MC.setup()
	]])
end

local T = MiniTest.new_set({ hooks = hooks })
local eq = MiniTest.expect.equality

local function setbuf(lines, cursor)
	child.api.nvim_buf_set_lines(0, 0, -1, true, lines)
	child.o.undolevels = child.o.undolevels
	if cursor then
		child.api.nvim_win_set_cursor(0, cursor)
	end
end

local function buf() return child.api.nvim_buf_get_lines(0, 0, -1, true) end

local function mark_count() return #child.api.nvim_buf_get_extmarks(0, child.lua_get("MC.NS"), 0, -1, {}) end

T["normal <A-n> matches whole word, edits all, and single u reverts atomically"] = function()
	setbuf({ "foo = 1", "foo_bar = 2", "foo = 3", "foo = 4" }, { 1, 0 })
	child.type_keys("<A-n>", "<A-n>", "cBAR<Esc>")
	eq(buf(), { "BAR = 1", "foo_bar = 2", "BAR = 3", "BAR = 4" })
	child.type_keys("u")
	eq(buf(), { "foo = 1", "foo_bar = 2", "foo = 3", "foo = 4" })
end

T["visual <A-n> matches arbitrary substring"] = function()
	setbuf({ "foo", "boot", "zoo" }, { 1, 1 })
	child.type_keys("vl", "<A-n>", "<A-n>", "cXX<Esc>")
	eq(buf(), { "fXX", "bXXt", "zXX" })
end

T["visual <A-n> handles single-char needle without col-0 jump"] = function()
	setbuf({ "a x b", "c x d" }, { 1, 2 })
	child.type_keys("v", "<A-n>", "cY<Esc>")
	eq(buf(), { "a Y b", "c Y d" })
end

T["visual <A-n> handles UTF-8 multibyte needle"] = function()
	local b = string.find("你好 世界", "世界", 1, true) - 1
	setbuf({ "你好 世界", "再见 世界" }, { 1, b })
	child.type_keys("vl", "<A-n>", "c朋友<Esc>")
	eq(buf(), { "你好 朋友", "再见 朋友" })
end

T["<A-x> skips middle match"] = function()
	setbuf({ "foo 1", "foo 2", "foo 3" }, { 1, 0 })
	child.type_keys("<A-n>", "<A-x>", "cBAR<Esc>")
	eq(buf(), { "BAR 1", "foo 2", "BAR 3" })
end

T["<A-p> unselects most recently added match"] = function()
	setbuf({ "foo 1", "foo 2", "foo 3" }, { 1, 0 })
	child.type_keys("<A-n>", "<A-n>", "<A-p>", "cBAR<Esc>")
	eq(buf(), { "BAR 1", "BAR 2", "foo 3" })
end

T["<A-S-n> selects all matches including multiple on the same line"] = function()
	setbuf({ "foo bar foo", "baz foo" }, { 1, 0 })
	child.type_keys("<A-S-n>", "cQUX<Esc>")
	eq(buf(), { "QUX bar QUX", "baz QUX" })
end

T["<A-j>/<A-k> preserves virtual col across short line and cascades insert"] = function()
	setbuf({ "abcdef", "x", "abcdef" }, { 1, 4 })
	child.type_keys("<A-j>", "<A-j>")
	eq(child.api.nvim_win_get_cursor(0), { 3, 4 })
	eq(mark_count(), 2)
	child.type_keys("iZ<Esc>")
	eq(buf(), { "abcdZef", "Zx", "abcdZef" })
end

T["<A-j><A-j><A-k> reverses direction and shrinks cursor count by 1"] = function()
	setbuf({ "aaa", "bbb", "ccc" }, { 1, 0 })
	child.type_keys("<A-j>", "<A-j>", "<A-k>")
	eq(mark_count(), 1)
	eq(child.api.nvim_win_get_cursor(0), { 2, 0 })
	child.type_keys("i!<Esc>")
	eq(buf(), { "!aaa", "!bbb", "ccc" })
end

T["<A-m> toggles cursor and <A-Right>/<A-Left> rotates without touching ]C/[C"] = function()
	setbuf({ "one", "two", "three" }, { 1, 0 })
	child.lua([[
		vim.keymap.set({ "n", "x", "o" }, "]C", function() error("must not invoke ]C") end, { buffer = true })
		vim.keymap.set({ "n", "x", "o" }, "[C", function() error("must not invoke [C") end, { buffer = true })
	]])

	child.type_keys("<A-m>")
	eq(mark_count(), 1)
	child.type_keys("<A-m>")
	eq(mark_count(), 0)

	child.type_keys("<A-m>", "j", "<A-m>", "j")
	eq(mark_count(), 2)
	eq(child.api.nvim_win_get_cursor(0), { 3, 0 })

	child.type_keys("<A-Right>")
	eq(child.api.nvim_win_get_cursor(0), { 1, 0 })
	eq(mark_count(), 2)

	child.type_keys("<A-Right>")
	eq(child.api.nvim_win_get_cursor(0), { 2, 0 })
	eq(mark_count(), 2)

	child.type_keys("<A-Left>")
	eq(child.api.nvim_win_get_cursor(0), { 1, 0 })
	eq(mark_count(), 2)

	child.type_keys("<A-Left>")
	eq(child.api.nvim_win_get_cursor(0), { 3, 0 })
	eq(mark_count(), 2)
end

T["<Esc> clears active cursors; when inactive clears hlsearch and feeds <Esc> through"] = function()
	setbuf({ "foo bar foo" }, { 1, 0 })
	child.o.hlsearch = true
	child.lua([[
		ESC_PASSTHROUGH = 0
		vim.on_key(function(key, typed)
			if key == "\27" and typed == "" then
				ESC_PASSTHROUGH = ESC_PASSTHROUGH + 1
			end
		end)
	]])

	child.type_keys("<A-m>")
	eq(child.lua_get("MC.has_cursors(0)"), true)
	child.type_keys("<Esc>")
	eq(child.lua_get("MC.has_cursors(0)"), false)
	eq(child.lua_get("ESC_PASSTHROUGH"), 0)

	child.type_keys("/foo<CR>")
	eq(child.lua_get("vim.v.hlsearch"), 1)
	child.type_keys("<Esc>")
	eq(child.lua_get("vim.v.hlsearch"), 0)
	eq(child.lua_get("ESC_PASSTHROUGH"), 1)
end

return T

-- lua/core/multicursor.lua 的端到端行为测试（Neovim 0.13 原生 nvim.multicursor）。
-- 全程通过 child.type_keys / nvim_input_mouse 走真实主循环与 CmdAtom 广播，覆盖：
--   * Normal 首次 <A-n> 仅选当前词（对齐 IDEA SelectNextOccurrence 与 #31 验收）、二次追加、单次 u 撤回；
--   * Visual 子串 / 单字符 / UTF-8 多字节、跳过、LIFO 回退（含跳过后回退）、全选保视口原位；
--   * 原生 Q 与 <A-n> 共存、{Visual}Q follow-mode 后 <A-j> 追加不平移、跨短行纵列克隆与反向收缩；
--   * 退出 Visual 后换词起手不串旧会话、]Q/[Q 与 ]C/[C 隔离、<A-LeftMouse> 点击打点；
--   * <Esc> 同按清光标与 hlsearch、gQ 恢复与无光标透传。

local H = require("tests.helpers")
local child, hooks = H.new_child()

local pre_restart = hooks.pre_case
hooks.pre_case = function()
	pre_restart()
	child.lua([[
		MC = require("core.multicursor")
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

T["normal <A-n> selects current word first; 2 presses edit first 2 matches and single u reverts"] = function()
	setbuf({ "foo = 1", "foo_bar = 2", "foo = 3", "foo = 4" }, { 1, 0 })
	child.type_keys("<A-n>", "<A-n>", "cBAR<Esc>")
	eq(buf(), { "BAR = 1", "foo_bar = 2", "BAR = 3", "foo = 4" })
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
	child.type_keys("<A-n>", "<A-n>", "<A-x>", "cBAR<Esc>")
	eq(buf(), { "BAR 1", "foo 2", "BAR 3" })
end

T["<A-p> unselects most recently added match (LIFO including after <A-x>)"] = function()
	setbuf({ "foo 1", "foo 2", "foo 3" }, { 1, 0 })
	child.type_keys("<A-n>", "<A-n>", "<A-n>", "<A-p>", "cBAR<Esc>")
	eq(buf(), { "BAR 1", "BAR 2", "foo 3" })

	child.type_keys("<Esc>")
	setbuf({ "foo 1", "foo 2", "foo 3", "foo 4" }, { 1, 0 })
	child.type_keys("<A-n>", "<A-n>", "<A-x>", "<A-n>", "<A-p>", "cBAR<Esc>")
	eq(buf(), { "BAR 1", "foo 2", "BAR 3", "foo 4" })
end

T["<A-S-n> selects all matches including same-line and keeps primary on current match"] = function()
	setbuf({ "foo bar foo", "baz foo" }, { 1, 0 })
	child.type_keys("<A-S-n>", "cQUX<Esc>")
	eq(buf(), { "QUX bar QUX", "baz QUX" })

	child.type_keys("<Esc>")
	setbuf({ "-- 1", "foo a", "-- 3", "foo b", "-- 5", "foo c" }, { 2, 0 })
	child.type_keys("<A-S-n>")
	eq(child.api.nvim_win_get_cursor(0)[1], 2)
	child.type_keys("cX<Esc>")
	eq(buf(), { "-- 1", "X a", "-- 3", "X b", "-- 5", "X c" })
end

T["non-matching Q cursors (different length and EOL) stay untouched; matching Q cursor edits"] = function()
	-- EOL non-matching Q cursor must not swallow newline into next line.
	setbuf({ "foo x", "ab", "zzz", "foo y" }, { 2, 1 })
	child.type_keys("Q", "k0", "<A-n>", "<A-n>", "d")
	eq(buf(), { " x", "ab", "zzz", " y" })

	-- Different-length non-matching Q cursor stays intact (matching native Q + zq*gv + cX),
	-- and unselected later matches stay untouched.
	child.type_keys("<Esc>")
	setbuf({ "foo x", "barbaz", "foo y", "foo z" }, { 2, 0 })
	child.type_keys("Q", "k", "<A-n>", "<A-n>", "cX<Esc>")
	eq(buf(), { "X x", "barbaz", "X y", "foo z" })

	-- Q cursor placed on an actual match participates in the edit alongside <A-n>.
	child.type_keys("<Esc>")
	setbuf({ "foo 0", "barbaz", "foo 1", "foo 2", "foo 3" }, { 1, 0 })
	child.type_keys("Q", "j", "Q", "j", "<A-n>", "<A-n>", "cX<Esc>")
	eq(buf(), { "X 0", "barbaz", "X 1", "X 2", "foo 3" })
end

T["selection cursor lands at match end so l/e extends forward and <A-n> re-seeds cleanly"] = function()
	setbuf({ "foo.b", "foo.b", "foo.c" }, { 1, 0 })
	child.type_keys("<A-n>", "ll", "<A-n>", "cZ<Esc>")
	eq(buf(), { "Z", "Z", "foo.c" })

	child.type_keys("<Esc>")
	setbuf({ "foo.a", "foo.b", "foo.c" }, { 1, 0 })
	child.type_keys("<A-n>", "<A-n>", "ee", "cZ<Esc>")
	eq(buf(), { "Z", "Z", "foo.c" })
end

T["leaving Visual and pressing <A-n> on another word starts fresh on new word"] = function()
	setbuf({ "foo a", "foo b", "bar c", "bar d", "foo e" }, { 1, 0 })
	child.type_keys("<A-n>", "<A-n>", "<Esc>", "j0", "<A-n>", "<A-n>", "cZ<Esc>")
	eq(buf(), { "foo a", "foo b", "Z c", "Z d", "foo e" })
end

T["<A-j>/<A-k> preserves curswant across short line and reverses cleanly"] = function()
	setbuf({ "abcdef", "x", "abcdef" }, { 1, 4 })
	child.type_keys("<A-j>", "<A-j>")
	eq(child.api.nvim_win_get_cursor(0), { 3, 4 })
	eq(mark_count(), 2)
	child.type_keys("iZ<Esc>")
	eq(buf(), { "abcdZef", "Zx", "abcdZef" })

	child.type_keys("<Esc>")
	setbuf({ "abcdef", "x", "abcdef" }, { 1, 4 })
	child.type_keys("<A-j>", "<A-k>")
	eq(mark_count(), 0)
	eq(child.api.nvim_win_get_cursor(0), { 1, 4 })
end

T["<A-j><A-j><A-k> reverses direction and shrinks cursor count by 1"] = function()
	setbuf({ "aaa", "bbb", "ccc" }, { 1, 0 })
	child.type_keys("<A-j>", "<A-j>", "<A-k>")
	eq(mark_count(), 1)
	eq(child.api.nvim_win_get_cursor(0), { 2, 0 })
	child.type_keys("i!<Esc>")
	eq(buf(), { "!aaa", "!bbb", "ccc" })
end

T["{Visual}Q follow-mode followed by <A-j> appends and <A-k> shrinks cleanly"] = function()
	setbuf({ "abc", "abc", "abc", "abc", "abc" }, { 1, 0 })
	child.type_keys("VjQ", "<A-j>", "iZ<Esc>")
	eq(buf(), { "Zabc", "Zabc", "Zabc", "abc", "abc" })

	child.type_keys("<Esc>")
	setbuf({ "abc 1", "abc 2", "abc 3", "abc 4" }, { 2, 0 })
	child.type_keys("VjQ", "<A-k>", "i!<Esc>")
	eq(buf(), { "abc 1", "!abc 2", "abc 3", "abc 4" })

	child.type_keys("<Esc>")
	setbuf({ "abc 1", "abc 2", "abc 3", "abc 4" }, { 2, 0 })
	child.type_keys("VjQ", "<A-k>", "<A-k>", "i!<Esc>")
	eq(buf(), { "!abc 1", "!abc 2", "abc 3", "abc 4" })
end

T["builtin Q toggles cursor and ]Q/[Q jumps without touching ]C/[C"] = function()
	setbuf({ "one", "two", "three" }, { 1, 0 })
	child.lua([[
		vim.keymap.set({ "n", "x", "o" }, "]C", function() error("must not invoke ]C") end, { buffer = true })
		vim.keymap.set({ "n", "x", "o" }, "[C", function() error("must not invoke [C") end, { buffer = true })
	]])

	child.type_keys("Q", "j", "Q", "j")
	eq(mark_count(), 2)
	eq(child.api.nvim_win_get_cursor(0), { 3, 0 })

	child.type_keys("[Q")
	eq(child.api.nvim_win_get_cursor(0), { 2, 0 })

	child.type_keys("[Q")
	eq(child.api.nvim_win_get_cursor(0), { 1, 0 })

	child.type_keys("]Q")
	eq(child.api.nvim_win_get_cursor(0), { 2, 0 })

	child.type_keys("<A-p>")
	eq(mark_count(), 1)
	child.type_keys("<A-p>")
	eq(mark_count(), 0)
	eq(child.api.nvim_win_get_cursor(0), { 1, 0 })
end

T["<A-LeftMouse> toggles secondary cursor at click position without moving primary"] = function()
	setbuf({ "hello world", "second line", "third line" }, { 1, 0 })
	child.o.mouse = "nvchr"
	-- Avoid back-to-back clicks being coalesced into <2-A-LeftMouse> double-click.
	child.o.mousetime = 0

	child.api.nvim_input_mouse("left", "press", "A", 0, 1, 2)
	child.api.nvim_input_mouse("left", "release", "A", 0, 1, 2)
	eq(mark_count(), 1)
	eq(child.api.nvim_win_get_cursor(0), { 1, 0 })

	child.api.nvim_input_mouse("left", "press", "A", 0, 1, 2)
	child.api.nvim_input_mouse("left", "release", "A", 0, 1, 2)
	eq(mark_count(), 0)
	eq(child.api.nvim_win_get_cursor(0), { 1, 0 })
end

T["<Esc> clears active cursors and hlsearch together (restorable via gQ); when inactive feeds <Esc> through"] = function()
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

	child.type_keys("/foo<CR>", "Q")
	eq(child.lua_get("vim.v.hlsearch"), 1)
	eq(child.lua_get("MC.has_cursors(0)"), true)
	child.type_keys("<Esc>")
	eq(child.lua_get("MC.has_cursors(0)"), false)
	eq(child.lua_get("vim.v.hlsearch"), 0)
	eq(child.lua_get("ESC_PASSTHROUGH"), 0)

	child.type_keys("gQ")
	eq(child.lua_get("MC.has_cursors(0)"), true)
	child.type_keys("<Esc>")
	eq(child.lua_get("MC.has_cursors(0)"), false)

	child.type_keys("/foo<CR>")
	eq(child.lua_get("vim.v.hlsearch"), 1)
	child.type_keys("<Esc>")
	eq(child.lua_get("vim.v.hlsearch"), 0)
	eq(child.lua_get("ESC_PASSTHROUGH"), 1)
end

return T

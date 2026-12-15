-- Multi-cursor keymap layer on Neovim 0.13's built-in "nvim.multicursor" engine.
-- Built-in Q / {Visual}Q / zq / q= / gQ / g<C-a> stay untouched; this module adds:
--   * <A-LeftMouse> -> <C-LeftMouse> (avoids macOS Ctrl+Click right-click)
--   * ]Q / [Q       -> ]C / [C       (keeps ]C/[C for @class.outer jumps)
--   * <A-n>/<A-S-n>/<A-x>/<A-p>      (.ideavimrc incremental word/selection match)
--   * <A-j>/<A-k>                    (.ideavimrc vertical caret clone via 1Qj / 2Qk2Q)
--   * <Esc>                          (clear cursors + nohlsearch / passthrough)
--
-- Single source of truth for cursor positions is the "nvim.multicursor" extmark
-- namespace; pre-existing Q / zq / mouse cursors are preserved across word picks.

local M = {}

local ns = vim.api.nvim_create_namespace("nvim.multicursor")
M.NS = ns

local esc_key = vim.keycode("<Esc>")

---@alias McPos [integer, integer]

---@class McHistoryItem
---@field pos McPos
---@field owned boolean True if added by <A-n> (not a pre-existing Q/mouse cursor)

---@class McPick
---@field pattern string Vim regex matching the needle
---@field anchored_pat string Cursor-anchored (\%#) Vim regex for native `gn` cascade
---@field char_len integer UTF-8 character count of needle
---@field byte_len integer Byte length of needle
---@field pos McPos 0-based start of current primary match
---@field end_col0 integer 0-based inclusive start byte of last char in primary match
---@field tick integer b:changedtick at last sync
---@field history McHistoryItem[] LIFO stack for <A-p>

---@type table<integer, McPick>
local picks = {}

---@param a McPos
---@param b McPos
---@return boolean
local function same_pos(a, b) return a[1] == b[1] and a[2] == b[2] end

---@param a McPos
---@param b McPos
---@return boolean
local function pos_lt(a, b) return a[1] < b[1] or (a[1] == b[1] and a[2] < b[2]) end

---@param list McPos[]
---@param pos McPos
---@return boolean
local function has_pos(list, pos)
	for _, p in ipairs(list) do
		if same_pos(p, pos) then
			return true
		end
	end
	return false
end

---@param buf integer
---@param row0 integer
---@param col0 integer
---@return integer?
local function find_extmark(buf, row0, col0)
	for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, { row0, col0 }, { row0, col0 }, {})) do
		if m[2] == row0 and m[3] == col0 then
			return m[1]
		end
	end
	return nil
end

---@param buf integer
---@return McPos[]
local function get_positions(buf)
	local out = {}
	for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})) do
		out[#out + 1] = { m[2], m[3] }
	end
	return out
end

-- Cycle ns to reset Neovim 0.13's C CmdAtom Visual-recording boundary while
-- keeping every live extmark (including Q / zq / mouse cursors).
---@param buf integer
---@param list McPos[]
---@param primary McPos
local function write_positions(buf, list, primary)
	vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
	for _, p in ipairs(list) do
		if not same_pos(p, primary) then
			vim.api.nvim_buf_set_extmark(buf, ns, p[1], p[2], {})
		end
	end
end

---@param buf? integer
---@return boolean
function M.has_cursors(buf) return #vim.api.nvim_buf_get_extmarks(buf or 0, ns, 0, -1, { limit = 1 }) > 0 end

---@return string? text, McPos? start_pos, integer? end_col0
local function visual_span()
	local p1, p2 = vim.fn.getpos("v"), vim.fn.getpos(".")
	local lines = vim.fn.getregion(p1, p2, { type = "v" })
	if #lines ~= 1 or lines[1] == "" then
		return nil
	end
	local reg = vim.fn.getregionpos(p1, p2, { type = "v" })
	local s, e = reg[1][1], reg[1][2]
	return lines[1], { s[2] - 1, s[3] - 1 }, e[3] - 1
end

---@param buf integer
---@return McPick?
local function active_pick(buf)
	local p = picks[buf]
	if not p or vim.fn.mode() ~= "v" or p.tick ~= vim.b[buf].changedtick then
		return nil
	end
	local _, start_pos, end_col0 = visual_span()
	if not start_pos or not same_pos(start_pos, p.pos) or end_col0 ~= p.end_col0 then
		return nil
	end
	return p
end

-- Select via cursor-anchored `\%#` + native `gn` so only cursors actually
-- standing on a match receive a Visual selection (non-matching Q cursors stay
-- untouched, matching native `zq*gv` semantics) and cursors land at selection
-- end `'>` so `l`/`e` extend forward naturally.
---@param buf integer
---@param p McPick
---@param pos McPos
---@param byte_len integer
---@param marks_to_keep McPos[]
local function select_at(buf, p, pos, byte_len, marks_to_keep)
	if vim.fn.mode() ~= "n" then
		vim.cmd("normal! \27")
	end
	write_positions(buf, marks_to_keep, pos)
	vim.api.nvim_win_set_cursor(0, { pos[1] + 1, pos[2] })
	p.pos = pos
	local line = vim.api.nvim_buf_get_lines(buf, pos[1], pos[1] + 1, false)[1] or ""
	local slice = line:sub(pos[2] + 1, pos[2] + byte_len)
	local last_char_off = vim.str_byteindex(slice, "utf-32", p.char_len - 1)
	p.end_col0 = pos[2] + last_char_off
	p.tick = vim.b[buf].changedtick
	vim.fn.setreg("/", p.anchored_pat)
	vim.api.nvim_feedkeys("gn", "ni", false)
end

---@param buf integer
---@param pattern string
---@param after McPos
---@param marks McPos[]
---@return McPos? pos, integer? byte_len
local function find_next(buf, pattern, after, marks)
	local wrapped
	for _, m in ipairs(vim.fn.matchbufline(buf, pattern, 1, "$")) do
		local pos = { m.lnum - 1, m.byteidx }
		if not same_pos(pos, after) and not has_pos(marks, pos) then
			if pos_lt(after, pos) then
				return pos, #m.text
			elseif vim.o.wrapscan and not wrapped then
				wrapped = { pos, #m.text }
			end
		end
	end
	if wrapped then
		return wrapped[1], wrapped[2]
	end
	return nil
end

---@param buf integer
---@return McPick? pick, McPos? start_pos
local function start_normal_pick(buf)
	local w = vim.fn.expand("<cword>")
	if w == "" then
		return nil
	end
	local esc = vim.fn.escape(w, "\\")
	local pat = "\\V\\C\\<" .. esc .. "\\>"
	local anchored = "\\V\\C\\%#\\<" .. esc .. "\\>"
	local cur = vim.api.nvim_win_get_cursor(0)
	local cur_lnum, cur_col = cur[1], cur[2]
	-- matchbufline rejects buf 0 (E158); always pass explicit bufnr.
	for _, m in ipairs(vim.fn.matchbufline(buf, pat, 1, "$")) do
		local on_cur = m.lnum == cur_lnum and cur_col >= m.byteidx and cur_col < m.byteidx + #m.text
		local after_cur = m.lnum > cur_lnum or (m.lnum == cur_lnum and m.byteidx >= cur_col)
		if on_cur or after_cur then
			local p = {
				pattern = pat,
				anchored_pat = anchored,
				char_len = vim.fn.strchars(w),
				byte_len = #m.text,
				pos = { m.lnum - 1, m.byteidx },
				end_col0 = m.byteidx,
				tick = vim.b[buf].changedtick,
				history = {},
			}
			picks[buf] = p
			return p, p.pos
		end
	end
	return nil
end

---@param buf integer
---@return McPick?
local function start_visual_pick(buf)
	local text, start_pos = visual_span()
	if not text or not start_pos then
		return nil
	end
	local esc = vim.fn.escape(text, "\\")
	local p = {
		pattern = "\\V\\C" .. esc,
		anchored_pat = "\\V\\C\\%#" .. esc,
		char_len = vim.fn.strchars(text),
		byte_len = #text,
		pos = start_pos,
		end_col0 = start_pos[2],
		tick = vim.b[buf].changedtick,
		history = {},
	}
	picks[buf] = p
	return p
end

function M.clear()
	local buf = vim.api.nvim_get_current_buf()
	vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
	picks[buf] = nil
end

function M.esc()
	if vim.v.cascading then
		return
	end
	local buf = vim.api.nvim_get_current_buf()
	if M.has_cursors(buf) then
		M.clear()
		vim.cmd("nohlsearch")
	else
		picks[buf] = nil
		vim.cmd("nohlsearch")
		vim.api.nvim_feedkeys(esc_key, "n", false)
	end
end

-- Normal mode: select current <cword> only (IDEA SelectNextOccurrence parity).
-- Visual mode: add current selection as secondary cursor and jump to next match.
function M.match_add()
	if vim.v.cascading then
		return
	end
	local buf = vim.api.nvim_get_current_buf()
	local marks = get_positions(buf)
	if vim.fn.mode() == "n" then
		local p, pos = start_normal_pick(buf)
		if p and pos then
			select_at(buf, p, pos, p.byte_len, marks)
		end
		return
	end
	if vim.fn.mode() ~= "v" then
		return
	end
	local p = active_pick(buf) or start_visual_pick(buf)
	if not p then
		return
	end
	local nxt, blen = find_next(buf, p.pattern, p.pos, marks)
	if nxt and blen then
		local prev = p.pos
		local owned = not has_pos(marks, prev)
		if owned then
			marks[#marks + 1] = prev
		end
		p.history[#p.history + 1] = { pos = prev, owned = owned }
		select_at(buf, p, nxt, blen, marks)
	end
end

function M.match_skip()
	if vim.v.cascading then
		return
	end
	local buf = vim.api.nvim_get_current_buf()
	local marks = get_positions(buf)
	if vim.fn.mode() == "n" then
		local p, pos = start_normal_pick(buf)
		if not p or not pos then
			return
		end
		local nxt, blen = find_next(buf, p.pattern, pos, marks)
		select_at(buf, p, nxt or pos, blen or p.byte_len, marks)
		return
	end
	if vim.fn.mode() ~= "v" then
		return
	end
	local p = active_pick(buf) or start_visual_pick(buf)
	if not p then
		return
	end
	local nxt, blen = find_next(buf, p.pattern, p.pos, marks)
	if nxt and blen then
		select_at(buf, p, nxt, blen, marks)
	end
end

-- Keep primary cursor anchored on the current match so long files do not scroll.
function M.match_all()
	if vim.v.cascading then
		return
	end
	local buf = vim.api.nvim_get_current_buf()
	local marks = get_positions(buf)
	local p, anchor
	if vim.fn.mode() == "n" then
		p, anchor = start_normal_pick(buf)
	elseif vim.fn.mode() == "v" then
		p = active_pick(buf) or start_visual_pick(buf)
		anchor = p and p.pos or nil
	end
	if not p or not anchor then
		return
	end
	p.history = {}
	for _, m in ipairs(vim.fn.matchbufline(buf, p.pattern, 1, "$")) do
		local pos = { m.lnum - 1, m.byteidx }
		if not same_pos(pos, anchor) and not has_pos(marks, pos) then
			marks[#marks + 1] = pos
		end
	end
	select_at(buf, p, anchor, p.byte_len, marks)
end

function M.remove_cursor()
	if vim.v.cascading then
		return
	end
	local buf = vim.api.nvim_get_current_buf()
	local p = active_pick(buf)
	if p then
		local marks = get_positions(buf)
		if #p.history > 0 then
			local top = table.remove(p.history)
			if top.owned then
				local kept = {}
				for _, m in ipairs(marks) do
					if not same_pos(m, top.pos) then
						kept[#kept + 1] = m
					end
				end
				marks = kept
			end
			select_at(buf, p, top.pos, p.byte_len, marks)
		else
			if vim.fn.mode() ~= "n" then
				vim.cmd("normal! \27")
			end
			write_positions(buf, marks, p.pos)
			vim.api.nvim_win_set_cursor(0, { p.pos[1] + 1, p.pos[2] })
			picks[buf] = nil
		end
		return
	end

	if vim.fn.mode() ~= "n" then
		vim.cmd("normal! \27")
	end
	local cur = vim.api.nvim_win_get_cursor(0)
	if find_extmark(buf, cur[1] - 1, cur[2]) then
		vim.cmd("normal! 2Q")
	elseif M.has_cursors(buf) then
		vim.cmd("normal! [C2Q")
	end
end

---@param buf integer
---@param lnum integer 1-based line number
---@param vcol integer 1-based virtual column
---@return integer 0-based byte col
local function col_at_vcol(buf, lnum, vcol)
	local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
	local c = vim.fn.virtcol2col(0, lnum, vcol) - 1
	return #line == 0 and 0 or math.max(0, math.min(c, #line - 1))
end

-- Stateless expr mapping: `1Qj`/`1Qk` natively disables `'follow'` (e.g. after
-- {Visual}Q) and relies on Vim's own curswant across shorter intermediate lines;
-- when stepping back from a leading edge (`tgt_has and not behind_has`),
-- `2Q<move>2Q` drops any coincident mark from {Visual}Q, disables `'follow'`,
-- and removes the target mark to shrink cleanly.
---@param dir 1|-1
---@return fun(): string
local function line_step(dir)
	local move = dir == 1 and "j" or "k"
	return function()
		local buf = vim.api.nvim_get_current_buf()
		local prefix = vim.fn.mode() ~= "n" and "<Esc>" or ""
		local lnum = vim.api.nvim_win_get_cursor(0)[1]
		local line_count = vim.api.nvim_buf_line_count(buf)
		local target = lnum + dir
		if target < 1 or target > line_count then
			return prefix
		end
		local vcol = math.min(vim.fn.winsaveview().curswant + 1, 0x7fffffff)
		local tgt_has = find_extmark(buf, target - 1, col_at_vcol(buf, target, vcol)) ~= nil
		local behind = lnum - dir
		local behind_has = behind >= 1
			and behind <= line_count
			and find_extmark(buf, behind - 1, col_at_vcol(buf, behind, vcol)) ~= nil
		if tgt_has and not behind_has then
			return prefix .. "2Q" .. move .. "2Q"
		end
		return prefix .. "1Q" .. move
	end
end

function M.setup()
	local set = vim.keymap.set
	set({ "n", "x" }, "<A-LeftMouse>", "<C-LeftMouse>", { desc = "MC: Toggle Cursor at Click" })
	set({ "n", "x", "o" }, "]Q", "]C", { desc = "MC: Next Cursor" })
	set({ "n", "x", "o" }, "[Q", "[C", { desc = "MC: Prev Cursor" })
	set({ "n", "x" }, "<A-n>", M.match_add, { desc = "MC: Select Next" })
	set({ "n", "x" }, "<A-S-n>", M.match_all, { desc = "MC: Select All" })
	set({ "n", "x" }, "<A-x>", M.match_skip, { desc = "MC: Skip & Next" })
	set({ "n", "x" }, "<A-p>", M.remove_cursor, { desc = "MC: Remove Cursor" })
	set({ "n", "x" }, "<A-j>", line_step(1), { expr = true, desc = "MC: Add Cursor Down" })
	set({ "n", "x" }, "<A-k>", line_step(-1), { expr = true, desc = "MC: Add Cursor Up" })
	set("n", "<Esc>", M.esc, { desc = "MC: Clear Cursors / nohlsearch" })

	-- Strip the cursor anchor `\%#` from @/ after leaving Visual mode (scheduled
	-- strictly after the synchronous CmdAtom cascade finishes) so `n`/`N` work.
	vim.api.nvim_create_autocmd("ModeChanged", {
		group = vim.api.nvim_create_augroup("UserMulticursorSearch", { clear = true }),
		pattern = "v:*",
		callback = function()
			vim.schedule(function()
				if vim.fn.mode() == "v" then
					return
				end
				local pat = vim.fn.getreg("/")
				if pat:find("\\%#", 1, true) then
					vim.fn.setreg("/", (pat:gsub("\\%%#", "", 1)))
				end
			end)
		end,
	})
end

return M

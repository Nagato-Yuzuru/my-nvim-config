-- Thin multi-cursor layer on Neovim 0.13's built-in "nvim.multicursor" engine.
-- Built-in Q/{Visual}Q/zq/q=/gQ/g<C-a> stay untouched; this module adds:
--   * <A-LeftMouse> -> <C-LeftMouse> (avoids macOS Ctrl+Click right-click)
--   * ]Q / [Q       -> ]C / [C       (keeps ]C/[C for @class.outer jumps)
--   * <A-n>/<A-S-n>/<A-x>/<A-p>      (.ideavimrc incremental word/selection match)
--   * <A-j>/<A-k>                    (.ideavimrc vertical caret clone with virtcol)
--   * <Esc>                          (clear cursors / nohlsearch passthrough)

local M = {}

local ns = vim.api.nvim_create_namespace("nvim.multicursor")
M.NS = ns

local esc_key = vim.keycode("<Esc>")

---@alias McPos [integer, integer]

---@class McSession
---@field pattern string Vim regex written to @/ for native `gn` cascade
---@field selected McPos[] LIFO stack of match starts; selected[#selected] is primary
---@field tick integer b:changedtick at last sync

---@class McLineState
---@field vcol integer 1-based virtual column preserved across shorter lines
---@field row0 integer
---@field col0 integer
---@field tick integer

---@type table<integer, McSession>
local sessions = {}

---@type table<integer, McLineState>
local line_state = {}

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
local function contains_pos(list, pos)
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

---@param buf? integer
---@return boolean
function M.has_cursors(buf) return #vim.api.nvim_buf_get_extmarks(buf or 0, ns, 0, -1, { limit = 1 }) > 0 end

---@param buf integer
---@return McSession?
local function active_session(buf)
	local s = sessions[buf]
	if not s then
		return nil
	end
	local valid = s.tick == vim.b[buf].changedtick
		and (M.has_cursors(buf) or (#s.selected == 1 and vim.fn.mode() == "v"))
	if not valid then
		sessions[buf] = nil
		return nil
	end
	return s
end

---@param buf integer
---@return McSession?
local function ensure_session(buf)
	local s = active_session(buf)
	if s then
		return s
	end

	local mode = vim.fn.mode()
	local pattern, start_pos

	if mode == "v" then
		local p1, p2 = vim.fn.getpos("v"), vim.fn.getpos(".")
		local lines = vim.fn.getregion(p1, p2, { type = "v" })
		if #lines ~= 1 or lines[1] == "" then
			return nil
		end
		local region = vim.fn.getregionpos(p1, p2, { type = "v" })
		pattern = "\\V\\C" .. vim.fn.escape(lines[1], "\\")
		start_pos = { region[1][1][2] - 1, region[1][1][3] - 1 }
	elseif mode == "n" then
		local needle = vim.fn.expand("<cword>")
		if needle == "" then
			return nil
		end
		pattern = "\\V\\C\\<" .. vim.fn.escape(needle, "\\") .. "\\>"
		local cur = vim.api.nvim_win_get_cursor(0)
		local cur_lnum, cur_col = cur[1], cur[2]
		-- matchbufline rejects buf 0 (E158); always pass explicit bufnr.
		for _, m in ipairs(vim.fn.matchbufline(buf, pattern, 1, "$")) do
			local on_cur = m.lnum == cur_lnum and cur_col >= m.byteidx and cur_col < m.byteidx + #m.text
			local after_cur = m.lnum > cur_lnum or (m.lnum == cur_lnum and m.byteidx >= cur_col)
			if on_cur or after_cur then
				start_pos = { m.lnum - 1, m.byteidx }
				break
			end
		end
		if not start_pos then
			return nil
		end
	else
		return nil
	end

	s = { pattern = pattern, selected = { start_pos }, tick = vim.b[buf].changedtick }
	sessions[buf] = s
	return s
end

-- Place secondary extmarks at match starts and let Neovim's native `gn` cascade
-- the Visual selection across all cursors (handles 1-char, UTF-8, and same-line).
---@param buf integer
---@param s McSession
local function sync_and_select(buf, s)
	if vim.fn.mode() ~= "n" then
		vim.cmd("normal! \27")
	end

	local primary = s.selected[#s.selected]
	vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
	for i = 1, #s.selected - 1 do
		local p = s.selected[i]
		if not same_pos(p, primary) then
			vim.api.nvim_buf_set_extmark(buf, ns, p[1], p[2], {})
		end
	end

	vim.api.nvim_win_set_cursor(0, { primary[1] + 1, primary[2] })
	vim.fn.setreg("/", s.pattern)
	s.tick = vim.b[buf].changedtick
	vim.api.nvim_feedkeys("gn", "ni", false)
end

---@param buf integer
---@param s McSession
---@return McPos?
local function find_next_match(buf, s)
	local after = s.selected[#s.selected]
	local wrapped
	for _, m in ipairs(vim.fn.matchbufline(buf, s.pattern, 1, "$")) do
		local pos = { m.lnum - 1, m.byteidx }
		if not contains_pos(s.selected, pos) then
			if pos_lt(after, pos) then
				return pos
			elseif vim.o.wrapscan and not wrapped then
				wrapped = pos
			end
		end
	end
	return wrapped
end

function M.clear()
	local buf = vim.api.nvim_get_current_buf()
	vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
	sessions[buf] = nil
	line_state[buf] = nil
end

function M.esc()
	local buf = vim.api.nvim_get_current_buf()
	if M.has_cursors(buf) or active_session(buf) ~= nil then
		M.clear()
	else
		sessions[buf] = nil
		line_state[buf] = nil
		vim.cmd("nohlsearch")
		vim.api.nvim_feedkeys(esc_key, "n", false)
	end
end

function M.match_add()
	local buf = vim.api.nvim_get_current_buf()
	line_state[buf] = nil
	local s = ensure_session(buf)
	if not s then
		return
	end
	local nxt = find_next_match(buf, s)
	if nxt then
		s.selected[#s.selected + 1] = nxt
	end
	sync_and_select(buf, s)
end

function M.match_skip()
	local buf = vim.api.nvim_get_current_buf()
	line_state[buf] = nil
	local s = ensure_session(buf)
	if not s then
		return
	end
	local nxt = find_next_match(buf, s)
	if nxt then
		s.selected[#s.selected] = nxt
	end
	sync_and_select(buf, s)
end

function M.match_all()
	local buf = vim.api.nvim_get_current_buf()
	line_state[buf] = nil
	local s = ensure_session(buf)
	if not s then
		return
	end
	local matches = vim.fn.matchbufline(buf, s.pattern, 1, "$")
	if #matches == 0 then
		return
	end
	local selected = {}
	for _, m in ipairs(matches) do
		selected[#selected + 1] = { m.lnum - 1, m.byteidx }
	end
	s.selected = selected
	sync_and_select(buf, s)
end

function M.remove_cursor()
	local buf = vim.api.nvim_get_current_buf()
	line_state[buf] = nil
	local s = active_session(buf)
	if s then
		if #s.selected > 1 then
			s.selected[#s.selected] = nil
			sync_and_select(buf, s)
		else
			if vim.fn.mode() ~= "n" then
				vim.cmd("normal! \27")
			end
			local keep = s.selected[1]
			vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
			vim.api.nvim_win_set_cursor(0, { keep[1] + 1, keep[2] })
			sessions[buf] = nil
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

---@param dir 1|-1
function M.line_add(dir)
	local buf = vim.api.nvim_get_current_buf()
	if vim.fn.mode() ~= "n" then
		vim.cmd("normal! \27")
	end
	sessions[buf] = nil

	local cur = vim.api.nvim_win_get_cursor(0)
	local cur_lnum, cur_col = cur[1], cur[2]
	local cur_row0 = cur_lnum - 1
	local tick = vim.b[buf].changedtick
	local st = line_state[buf]
	local vcol = (st and st.tick == tick and st.row0 == cur_row0 and st.col0 == cur_col) and st.vcol
		or vim.fn.virtcol(".")

	local target_lnum = cur_lnum + dir
	if target_lnum < 1 or target_lnum > vim.api.nvim_buf_line_count(buf) then
		return
	end

	local target_row0 = target_lnum - 1
	local line = vim.api.nvim_buf_get_lines(buf, target_row0, target_lnum, false)[1] or ""
	local c = vim.fn.virtcol2col(0, target_lnum, vcol) - 1
	local target_col = #line == 0 and 0 or math.max(0, math.min(c, #line - 1))

	local existing = find_extmark(buf, target_row0, target_col)
	if existing then
		vim.api.nvim_buf_del_extmark(buf, ns, existing)
	elseif not find_extmark(buf, cur_row0, cur_col) then
		vim.api.nvim_buf_set_extmark(buf, ns, cur_row0, cur_col, {})
	end

	vim.api.nvim_win_set_cursor(0, { target_lnum, target_col })
	line_state[buf] = { vcol = vcol, row0 = target_row0, col0 = target_col, tick = tick }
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
	set({ "n", "x" }, "<A-j>", function() M.line_add(1) end, { desc = "MC: Add Cursor Down" })
	set({ "n", "x" }, "<A-k>", function() M.line_add(-1) end, { desc = "MC: Add Cursor Up" })
	set("n", "<Esc>", M.esc, { desc = "MC: Clear Cursors / nohlsearch" })
end

return M

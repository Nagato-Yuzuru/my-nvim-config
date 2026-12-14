-- Multi-cursor engine on Neovim 0.13's native "nvim.multicursor" namespace.
-- Keymaps match .ideavimrc (<A-n>/<A-S-n>/<A-x>/<A-p>/<A-j>/<A-k>/<A-m>/<A-Left>/<A-Right>/<Esc>);
-- <C-LeftMouse> uses Neovim 0.13's built-in mapping (:help mcursor-mouse).

local M = {}

local ns = vim.api.nvim_create_namespace("nvim.multicursor")
M.NS = ns

local esc_key = vim.keycode("<Esc>")

---@class McPos
---@field [1] integer 0-based row
---@field [2] integer 0-based byte col

---@class McSession
---@field pattern string Vim regex matching the needle
---@field char_len integer UTF-8 character count of needle
---@field selected McPos[] Canonical match starts; selected[#selected] is primary
---@field base_marks McPos[] Pre-existing extmarks captured when session started
---@field tick integer b:changedtick at last sync

---@class McLineState
---@field vcol integer 1-based virtual column preserved across shorter lines
---@field row0 integer 0-based row after last line_add
---@field col0 integer 0-based byte col after last line_add
---@field tick integer b:changedtick at last line_add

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
---@return integer[][]
local function get_extmarks(buf) return vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}) end

---@param buf integer
---@param row0 integer
---@param col0 integer
---@return integer? id
local function find_extmark(buf, row0, col0)
	for _, m in ipairs(get_extmarks(buf)) do
		if m[2] == row0 and m[3] == col0 then
			return m[1]
		end
	end
	return nil
end

---@param buf? integer
---@return boolean
function M.has_cursors(buf) return #vim.api.nvim_buf_get_extmarks(buf or 0, ns, 0, -1, {}) > 0 end

-- Session stays valid only while buffer text is untouched and either secondary
-- extmarks still exist or the single-match Visual selection is still active.
---@param buf integer
---@return McSession?
local function active_session(buf)
	local s = sessions[buf]
	if not s then
		return nil
	end
	local valid = s.tick == vim.b[buf].changedtick
		and (M.has_cursors(buf) or (#s.selected <= 1 and vim.fn.mode() == "v"))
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

	local base_marks = {}
	for _, m in ipairs(get_extmarks(buf)) do
		base_marks[#base_marks + 1] = { m[2], m[3] }
	end

	local mode = vim.fn.mode()
	local pattern, char_len, start_pos

	if mode == "v" then
		local p1 = vim.fn.getpos("v")
		local p2 = vim.fn.getpos(".")
		local lines = vim.fn.getregion(p1, p2, { type = "v" })
		if #lines ~= 1 or lines[1] == "" then
			return nil
		end
		local region = vim.fn.getregionpos(p1, p2, { type = "v" })
		local needle = lines[1]
		pattern = "\\V\\C" .. vim.fn.escape(needle, "\\")
		char_len = vim.fn.strchars(needle)
		start_pos = { region[1][1][2] - 1, region[1][1][3] - 1 }
	elseif mode == "n" then
		local needle = vim.fn.expand("<cword>")
		if needle == "" then
			return nil
		end
		pattern = "\\V\\C\\<" .. vim.fn.escape(needle, "\\") .. "\\>"
		char_len = vim.fn.strchars(needle)
		-- matchbufline rejects buf 0 (E158); always pass explicit bufnr.
		local matches = vim.fn.matchbufline(buf, pattern, 1, "$")
		local cur = vim.api.nvim_win_get_cursor(0)
		local cur_lnum, cur_col = cur[1], cur[2]
		for _, m in ipairs(matches) do
			if m.lnum == cur_lnum and cur_col >= m.byteidx and cur_col < m.byteidx + #m.text then
				start_pos = { m.lnum - 1, m.byteidx }
				break
			end
		end
		if not start_pos then
			for _, m in ipairs(matches) do
				if m.lnum > cur_lnum or (m.lnum == cur_lnum and m.byteidx >= cur_col) then
					start_pos = { m.lnum - 1, m.byteidx }
					break
				end
			end
		end
		if not start_pos then
			return nil
		end
	else
		return nil
	end

	s = {
		pattern = pattern,
		char_len = char_len,
		selected = { start_pos },
		base_marks = base_marks,
		tick = vim.b[buf].changedtick,
	}
	sessions[buf] = s
	return s
end

-- Place secondary marks at canonical starts and re-enter Visual via typeahead.
-- `normal! v{N}l` inside a mapping does not emit a user-level CmdAtom and fails
-- to cascade Visual selection to secondary extmarks; prepending via feedkeys
-- ("ni") runs through the main loop and cascades properly.
---@param buf integer
---@param s McSession
local function sync_and_select(buf, s)
	if vim.fn.mode() ~= "n" then
		vim.cmd("normal! \27")
	end

	local primary = s.selected[#s.selected]
	vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)

	for _, p in ipairs(s.base_marks) do
		if not same_pos(p, primary) then
			vim.api.nvim_buf_set_extmark(buf, ns, p[1], p[2], {})
		end
	end
	for i = 1, #s.selected - 1 do
		local p = s.selected[i]
		if not same_pos(p, primary) then
			vim.api.nvim_buf_set_extmark(buf, ns, p[1], p[2], {})
		end
	end

	vim.api.nvim_win_set_cursor(0, { primary[1] + 1, primary[2] })
	s.tick = vim.b[buf].changedtick

	-- Avoid "v0l" for 1-char needles ("0" would jump to column 0).
	local sel_keys = s.char_len <= 1 and "v" or ("v%dl"):format(s.char_len - 1)
	vim.api.nvim_feedkeys(sel_keys, "ni", false)
end

---@param buf integer
---@param pattern string
---@param after McPos
---@param excluded McPos[]
---@param base_marks McPos[]
---@return McPos?
local function find_next_match(buf, pattern, after, excluded, base_marks)
	local matches = vim.fn.matchbufline(buf, pattern, 1, "$")
	local wrapped
	for _, m in ipairs(matches) do
		local pos = { m.lnum - 1, m.byteidx }
		if not contains_pos(excluded, pos) and not contains_pos(base_marks, pos) then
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
	local nxt = find_next_match(buf, s.pattern, s.selected[#s.selected], s.selected, s.base_marks)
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
	local nxt = find_next_match(buf, s.pattern, s.selected[#s.selected], s.selected, s.base_marks)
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
		local pos = { m.lnum - 1, m.byteidx }
		if not contains_pos(s.base_marks, pos) then
			selected[#selected + 1] = pos
		end
	end
	if #selected == 0 then
		return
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
			for _, p in ipairs(s.base_marks) do
				if not same_pos(p, keep) then
					vim.api.nvim_buf_set_extmark(buf, ns, p[1], p[2], {})
				end
			end
			vim.api.nvim_win_set_cursor(0, { keep[1] + 1, keep[2] })
			sessions[buf] = nil
		end
		return
	end

	if vim.fn.mode() ~= "n" then
		vim.cmd("normal! \27")
	end
	local marks = get_extmarks(buf)
	if #marks == 0 then
		return
	end
	local cur = vim.api.nvim_win_get_cursor(0)
	local cur_row0, cur_col0 = cur[1] - 1, cur[2]
	local on_cur = find_extmark(buf, cur_row0, cur_col0)
	if on_cur then
		vim.api.nvim_buf_del_extmark(buf, ns, on_cur)
		return
	end

	local target = marks[#marks]
	for i = #marks, 1, -1 do
		if pos_lt({ marks[i][2], marks[i][3] }, { cur_row0, cur_col0 }) then
			target = marks[i]
			break
		end
	end
	vim.api.nvim_buf_del_extmark(buf, ns, target[1])
	vim.api.nvim_win_set_cursor(0, { target[2] + 1, target[3] })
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
	local vcol
	if st and st.tick == tick and st.row0 == cur_row0 and st.col0 == cur_col then
		vcol = st.vcol
	else
		vcol = vim.fn.virtcol(".")
	end

	local line_count = vim.api.nvim_buf_line_count(buf)
	local target_lnum = cur_lnum + dir
	if target_lnum < 1 or target_lnum > line_count then
		return
	end

	local target_row0 = target_lnum - 1
	local line = vim.api.nvim_buf_get_lines(buf, target_row0, target_lnum, false)[1] or ""
	local c = vim.fn.virtcol2col(0, target_lnum, vcol) - 1
	local target_col = #line == 0 and 0 or math.max(0, math.min(c, #line - 1))

	local existing = find_extmark(buf, target_row0, target_col)
	if existing then
		-- Reversing direction shrinks back over the previously placed cursor.
		vim.api.nvim_buf_del_extmark(buf, ns, existing)
	elseif not find_extmark(buf, cur_row0, cur_col) then
		vim.api.nvim_buf_set_extmark(buf, ns, cur_row0, cur_col, {})
	end

	vim.api.nvim_win_set_cursor(0, { target_lnum, target_col })
	line_state[buf] = { vcol = vcol, row0 = target_row0, col0 = target_col, tick = tick }
end

function M.toggle_here()
	local buf = vim.api.nvim_get_current_buf()
	sessions[buf] = nil
	line_state[buf] = nil
	local cur = vim.api.nvim_win_get_cursor(0)
	local row0, col0 = cur[1] - 1, cur[2]
	local existing = find_extmark(buf, row0, col0)
	if existing then
		vim.api.nvim_buf_del_extmark(buf, ns, existing)
	else
		vim.api.nvim_buf_set_extmark(buf, ns, row0, col0, {})
	end
end

-- Pure-Lua rotation over sorted cursor positions: avoids Neovim's built-in
-- ]C/[C which drops the old primary cursor and collides with textobjects.lua.
---@param dir 1|-1
local function rotate_cursor(dir)
	local buf = vim.api.nvim_get_current_buf()
	local mode = vim.fn.mode()
	local s = active_session(buf)
	if s and #s.selected > 1 and mode == "v" then
		local primary = s.selected[#s.selected]
		local sorted = {}
		for _, p in ipairs(s.selected) do
			sorted[#sorted + 1] = p
		end
		table.sort(sorted, pos_lt)
		local uniq = {}
		for _, p in ipairs(sorted) do
			if #uniq == 0 or not same_pos(uniq[#uniq], p) then
				uniq[#uniq + 1] = p
			end
		end
		if #uniq <= 1 then
			return
		end
		local idx = 1
		for i, p in ipairs(uniq) do
			if same_pos(p, primary) then
				idx = i
				break
			end
		end
		local target_idx = ((idx - 1 + dir) % #uniq) + 1
		local new_selected = {}
		for i, p in ipairs(uniq) do
			if i ~= target_idx then
				new_selected[#new_selected + 1] = p
			end
		end
		new_selected[#new_selected + 1] = uniq[target_idx]
		s.selected = new_selected
		sync_and_select(buf, s)
		return
	end

	if mode ~= "n" then
		return
	end
	line_state[buf] = nil

	local cur = vim.api.nvim_win_get_cursor(0)
	local cur_pos = { cur[1] - 1, cur[2] }
	local all = { cur_pos }
	for _, m in ipairs(get_extmarks(buf)) do
		all[#all + 1] = { m[2], m[3] }
	end
	table.sort(all, pos_lt)

	local uniq = {}
	for _, p in ipairs(all) do
		if #uniq == 0 or not same_pos(uniq[#uniq], p) then
			uniq[#uniq + 1] = p
		end
	end
	if #uniq <= 1 then
		return
	end

	local idx = 1
	for i, p in ipairs(uniq) do
		if same_pos(p, cur_pos) then
			idx = i
			break
		end
	end
	local target_idx = ((idx - 1 + dir) % #uniq) + 1

	vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
	for i, p in ipairs(uniq) do
		if i ~= target_idx then
			vim.api.nvim_buf_set_extmark(buf, ns, p[1], p[2], {})
		end
	end
	vim.api.nvim_win_set_cursor(0, { uniq[target_idx][1] + 1, uniq[target_idx][2] })
end

function M.next_cursor() rotate_cursor(1) end

function M.prev_cursor() rotate_cursor(-1) end

function M.setup()
	local set = vim.keymap.set
	set({ "n", "x" }, "<A-n>", M.match_add, { desc = "MC: Select Next" })
	set({ "n", "x" }, "<A-S-n>", M.match_all, { desc = "MC: Select All" })
	set({ "n", "x" }, "<A-x>", M.match_skip, { desc = "MC: Skip & Next" })
	set({ "n", "x" }, "<A-p>", M.remove_cursor, { desc = "MC: Remove Cursor" })
	set({ "n", "x" }, "<A-j>", function() M.line_add(1) end, { desc = "MC: Add Cursor Down" })
	set({ "n", "x" }, "<A-k>", function() M.line_add(-1) end, { desc = "MC: Add Cursor Up" })
	set("n", "<A-m>", M.toggle_here, { desc = "MC: Toggle Cursor Here" })
	set({ "n", "x" }, "<A-Left>", M.prev_cursor, { desc = "MC: Prev Cursor" })
	set({ "n", "x" }, "<A-Right>", M.next_cursor, { desc = "MC: Next Cursor" })
	set("n", "<Esc>", M.esc, { desc = "MC: Clear Cursors / nohlsearch" })
end

return M

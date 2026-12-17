-- Project root working directory management via Neovim 0.13 `:bcd` (`:help project-dir`).
--
-- Contract:
--   * Markers (`M.MARKERS`) share equal priority (`{ M.MARKERS }`): upward traversal
--     picks the nearest matching ancestor; `/`, `$HOME`, and `$HOME` ancestors are
--     rejected via `tools.lsp_root.overbroad`.
--   * Focused path buffers (files, directories, `BufReadCmd` media) get buffer-scoped
--     `:bcd` on `BufEnter`/`BufFilePost` so split windows across repos keep independent
--     cwds; `DirChanged` (`buffer`) syncs global `:cd` so non-file buffers (quickfix,
--     terminal, help, scratch, floats) and `getcwd(0)` callers (`Snacks.picker`) follow
--     the active buffer directory.
--   * Buffer-local `:bcd` overrides `:cd` and `:lcd`; manual `:bcd <dir>` or `:bcd!`
--     overrides on a buffer are preserved across `:e!`, `autoread`, and `BufEnter`.
local M = {}

---@type string[]
M.MARKERS = { ".git", "go.mod", "pyproject.toml", "Makefile" }

---@param buf integer
---@return boolean
local function is_focused(buf)
	-- `bufload()` runs autocmds inside a temporary `autocmd` context-switch window
	-- where `nvim_get_current_buf()` is temporarily `buf`; exclude it so background
	-- loads never mutate global `:cd` or emit spurious `DirChanged` events.
	return buf == vim.api.nvim_get_current_buf() and vim.fn.win_gettype() ~= "autocmd"
end

---@param dir string
local function sync_global(dir)
	if dir ~= "" and vim.fn.isdirectory(dir) == 1 and vim.fn.getcwd(-1, -1) ~= dir then
		vim.fn.chdir(dir, "global")
	end
end

---@param buf integer
---@param fn fun()
local function silent_buf_call(buf, fn)
	local ei = vim.o.eventignore
	vim.o.eventignore = ei == "" and "DirChanged" or (ei .. ",DirChanged")
	local ok, err = pcall(vim.api.nvim_buf_call, buf, fn)
	vim.o.eventignore = ei
	if not ok then
		error(err, 0)
	end
end

---@param buf integer
---@param focused boolean
local function clear_bcd(buf, focused)
	if focused then
		vim.cmd("silent! bcd!")
	else
		silent_buf_call(buf, function() vim.cmd("silent! bcd!") end)
	end
end

---@param buf integer
---@return string?
local function buf_path(buf)
	if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then
		return nil
	end
	local name = vim.api.nvim_buf_get_name(buf)
	if name == "" then
		return nil
	end
	if vim.startswith(name, "file://") then
		name = vim.uri_to_fname(name)
	elseif name:find("^[%a][%w+.-]*://") then
		-- Reject virtual URI schemes (`term://` fires `BufFilePost` before `buftype`
		-- becomes `"terminal"`; `diffview://`, `oil://`, `fugitive://`, etc.).
		return nil
	end
	return name
end

---@param buf integer
---@return string?
function M.resolve(buf)
	local path = buf_path(buf)
	if not path then
		return nil
	end
	local root = vim.fs.root(path, { M.MARKERS })
	if not root or require("tools.lsp_root").overbroad(root) or vim.fn.isdirectory(root) ~= 1 then
		return nil
	end
	return root
end

---@param buf integer
---@return boolean
function M.apply(buf)
	local path = buf_path(buf)
	if not path then
		return false
	end

	local focused = is_focused(buf)
	local has_local = vim.fn.haslocaldir(-1, -1, buf) == 1
	local cur_bcd = has_local and vim.fn.getcwd(-1, -1, buf) or nil
	local state = vim.b[buf].project_root
	local same_file = type(state) == "table" and state.file == path

	-- Directory removed on disk (e.g. `git worktree remove`): drop stale auto `:bcd`
	-- instead of failing with E344.
	if cur_bcd and vim.fn.isdirectory(cur_bcd) ~= 1 then
		if same_file and cur_bcd == state.root then
			vim.b[buf].project_root = nil
			clear_bcd(buf, focused)
		end
		return false
	end

	-- Respect manual `:bcd <dir>` or `:bcd!` on the same buffer path across `:e!`,
	-- `autoread`, and `BufEnter`.
	local manual = (same_file and cur_bcd ~= state.root) or (state == nil and has_local)
	if manual then
		return false
	end

	local root = M.resolve(buf)
	if not root then
		if state ~= nil then
			vim.b[buf].project_root = nil
			if has_local then
				clear_bcd(buf, focused)
			end
		end
		return false
	end

	vim.b[buf].project_root = { file = path, root = root }
	if cur_bcd ~= root then
		if focused then
			vim.fn.chdir(root, "buffer")
			sync_global(root)
		else
			silent_buf_call(buf, function() vim.fn.chdir(root, "buffer") end)
		end
	elseif focused and vim.uv.cwd() == root then
		-- Do not call `chdir(..., "global")` while `uv.cwd() ~= root` inside `BufEnter`:
		-- pre-empting `os_chdir` suppresses Neovim's native `DirChanged("buffer")` on `:buffer`.
		sync_global(root)
	end
	return true
end

function M.setup()
	local group = vim.api.nvim_create_augroup("UserProjectRoot", { clear = true })
	vim.api.nvim_create_autocmd({ "BufEnter", "BufFilePost" }, {
		group = group,
		nested = true,
		callback = function(ev)
			if is_focused(ev.buf) then
				M.apply(ev.buf)
			end
		end,
	})
	vim.api.nvim_create_autocmd("DirChanged", {
		group = group,
		pattern = "buffer",
		callback = function(ev)
			if vim.fn.win_gettype() ~= "autocmd" then
				sync_global(ev.file)
			end
		end,
	})
end

return M

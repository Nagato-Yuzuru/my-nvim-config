-- Project root working directory management via Neovim 0.13 `:bcd` (`:help project-dir`).
--
-- Contract:
--   * Markers (`M.MARKERS`) share equal priority (`{ M.MARKERS }`): upward traversal
--     picks the nearest matching ancestor; `/`, `$HOME`, and `$HOME` ancestors are
--     rejected via `tools.lsp_root.overbroad`.
--   * Each project file buffer gets buffer-scoped `:bcd` so split windows across repos
--     keep independent cwds; focusing a project buffer also updates global `:cd` as a
--     fallback for non-file buffers (quickfix, terminal, help, scratch, floats).
--   * Buffer-local `:bcd` overrides `:cd` and `:lcd`; manual directory overrides inside
--     a project buffer require `:bcd <dir>` or `:bcd!` to unset buffer scope.
local M = {}

---@type string[]
M.MARKERS = { ".git", "go.mod", "pyproject.toml", "Makefile" }

---@param buf integer
---@return boolean
local function is_focused(buf)
	-- `bufload()` runs autocmds inside a temporary `autocmd` context-switch window
	-- where `nvim_get_current_buf()` is temporarily `buf`; exclude it so background
	-- loads never mutate global `:cd`.
	return buf == vim.api.nvim_get_current_buf() and vim.fn.win_gettype() ~= "autocmd"
end

---@param buf integer
---@return string?
function M.resolve(buf)
	if not vim.api.nvim_buf_is_valid(buf) then
		return nil
	end
	if vim.bo[buf].buftype ~= "" or vim.api.nvim_buf_get_name(buf) == "" then
		return nil
	end
	local root = vim.fs.root(buf, { M.MARKERS })
	if not root or require("tools.lsp_root").overbroad(root) then
		return nil
	end
	return root
end

---@param buf integer
---@return boolean
function M.apply(buf)
	local root = M.resolve(buf)
	if not root then
		return false
	end
	-- `chdir()` avoids Ex `%`/`#` filename expansion; `nvim_buf_call` scopes buffer
	-- cwd to `buf` without touching the focused window during background `bufload()`.
	vim.api.nvim_buf_call(buf, function() vim.fn.chdir(root, "buffer") end)
	if is_focused(buf) and vim.fn.getcwd(-1, -1) ~= root then
		vim.fn.chdir(root, "global")
	end
	return true
end

function M.setup()
	local group = vim.api.nvim_create_augroup("UserProjectRoot", { clear = true })
	vim.api.nvim_create_autocmd({ "BufReadPost", "BufNewFile", "BufFilePost" }, {
		group = group,
		callback = function(ev) M.apply(ev.buf) end,
	})
	vim.api.nvim_create_autocmd("BufEnter", {
		group = group,
		callback = function(ev)
			if is_focused(ev.buf) and vim.fn.haslocaldir(-1, -1, ev.buf) == 1 then
				local dir = vim.fn.getcwd(-1, -1, ev.buf)
				if dir ~= "" and vim.fn.getcwd(-1, -1) ~= dir then
					vim.fn.chdir(dir, "global")
				end
			end
		end,
	})
end

return M

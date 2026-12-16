-- Boundary and behavioral tests for lua/tools/project_root.lua (Neovim 0.13 `:bcd`
-- + global `:cd` fallback + equal-priority `vim.fs.root()` + `lsp_root.overbroad()`).
-- Uses a fake $HOME and launch directory under tempname().

local H = require("tests.helpers")
local child, hooks = H.new_child()

local pre_restart = hooks.pre_case
hooks.pre_case = function()
	pre_restart()
	child.lua([[
		PR = require("tools.project_root")
		-- BASE/home acts as fake $HOME; BASE itself acts as an ancestor of $HOME.
		-- realpath removes macOS /var -> /private/var symlink mismatch.
		BASE = (function()
			local d = vim.fn.tempname() .. "-projroot"
			vim.fn.mkdir(d .. "/home", "p")
			return vim.uv.fs_realpath(d)
		end)()
		HOME = BASE .. "/home"
		vim.uv.os_setenv("HOME", HOME)
		function MK(rel) vim.fn.mkdir(HOME .. "/" .. rel, "p") end
		function TOUCH(rel)
			local abs = HOME .. "/" .. rel
			vim.fn.mkdir(vim.fs.dirname(abs), "p")
			vim.fn.writefile({}, abs)
			return abs
		end
		MK("launch")
		LAUNCH = HOME .. "/launch"
		vim.fn.chdir(LAUNCH, "global")
	]])
end

local T = MiniTest.new_set({ hooks = hooks })
local eq = MiniTest.expect.equality

T["markers"] = MiniTest.new_set({
	parametrize = {
		{ ".git", true },
		{ "go.mod", false },
		{ "pyproject.toml", false },
		{ "Makefile", false },
	},
})

T["markers"]["sets buffer-local and global fallback cwd for nested file"] = function(marker, is_dir)
	child.lua(
		[[
		local marker, is_dir = ...
		if is_dir then
			MK("repo/" .. marker)
		else
			TOUCH("repo/" .. marker)
		end
		local f = TOUCH("repo/a/b/file.txt")
		PR.setup()
		vim.cmd.edit(f)
		BUF = vim.api.nvim_get_current_buf()
	]],
		{ marker, is_dir }
	)
	local want = child.lua_get("HOME") .. "/repo"
	eq(child.lua_get("vim.fn.getcwd()"), want)
	eq(child.lua_get("vim.uv.cwd()"), want)
	eq(child.lua_get("vim.fn.getcwd(-1, -1)"), want)
	eq(child.lua_get("vim.fn.haslocaldir(-1, -1, BUF)"), 1)
end

T["equal marker priority: nested go.mod wins over outer monorepo .git"] = function()
	child.lua([[
		MK("mono/.git")
		TOUCH("mono/svc/go.mod")
		local f = TOUCH("mono/svc/main.go")
		PR.setup()
		vim.cmd.edit(f)
		BUF = vim.api.nvim_get_current_buf()
	]])
	local want = child.lua_get("HOME") .. "/mono/svc"
	eq(child.lua_get("PR.resolve(BUF)"), want)
	eq(child.lua_get("vim.fn.getcwd()"), want)
	eq(child.lua_get("vim.fn.getcwd(-1, -1)"), want)
	eq(child.lua_get("vim.fn.haslocaldir(-1, -1, BUF)"), 1)
end

T["equal marker priority: project under ~/.git resolves to inner project"] = function()
	child.lua([[
		MK(".git")
		TOUCH("proj/go.mod")
		local f = TOUCH("proj/a.go")
		PR.setup()
		vim.cmd.edit(f)
		BUF = vim.api.nvim_get_current_buf()
	]])
	local want = child.lua_get("HOME") .. "/proj"
	eq(child.lua_get("PR.resolve(BUF)"), want)
	eq(child.lua_get("vim.fn.getcwd()"), want)
	eq(child.lua_get("vim.fn.getcwd(-1, -1)"), want)
	eq(child.lua_get("vim.fn.haslocaldir(-1, -1, BUF)"), 1)
end

T["non-file buffers inherit last focused project root via global fallback"] = function()
	child.lua([[
		MK("mono/.git")
		TOUCH("mono/svc/go.mod")
		local f = TOUCH("mono/svc/main.go")
		PR.setup()
		vim.cmd.edit(f)
		vim.cmd.copen()
		QF_BUF = vim.api.nvim_get_current_buf()
	]])
	local want = child.lua_get("HOME") .. "/mono/svc"
	eq(child.lua_get("vim.fn.haslocaldir(-1, -1, QF_BUF)"), 0)
	eq(child.lua_get("vim.fn.getcwd()"), want)
	eq(child.lua_get("vim.uv.cwd()"), want)
end

T["multi-repo split in one tabpage isolates cwd per window and tracks focused fallback"] = function()
	child.lua([[
		MK("repo_a/.git")
		TOUCH("repo_b/go.mod")
		local fa = TOUCH("repo_a/sub/a.lua")
		local fb = TOUCH("repo_b/pkg/b.go")
		PR.setup()
		vim.cmd.edit(fa)
		WIN_A = vim.api.nvim_get_current_win()
		vim.cmd.vsplit(fb)
		WIN_B = vim.api.nvim_get_current_win()
		BUF_B = vim.api.nvim_get_current_buf()
	]])
	local home = child.lua_get("HOME")
	local repo_a = home .. "/repo_a"
	local repo_b = home .. "/repo_b"

	eq(child.lua_get("vim.fn.getcwd()"), repo_b)
	eq(child.lua_get("vim.uv.cwd()"), repo_b)
	eq(child.lua_get("vim.fn.getcwd(-1, -1)"), repo_b)

	child.lua("vim.api.nvim_set_current_win(WIN_A)")
	eq(child.lua_get("vim.fn.getcwd()"), repo_a)
	eq(child.lua_get("vim.uv.cwd()"), repo_a)
	eq(child.lua_get("vim.fn.getcwd(-1, -1)"), repo_a)
	eq(child.lua_get("vim.fn.getcwd(-1, -1, BUF_B)"), repo_b)

	child.lua("vim.cmd.copen()")
	eq(child.lua_get("vim.fn.getcwd()"), repo_a)
	child.lua("vim.cmd.cclose()")

	child.lua("vim.api.nvim_set_current_win(WIN_B)")
	eq(child.lua_get("vim.fn.getcwd()"), repo_b)
	eq(child.lua_get("vim.uv.cwd()"), repo_b)
	eq(child.lua_get("vim.fn.getcwd(-1, -1)"), repo_b)
end

T["background bufload scopes :bcd to loaded buffer without clobbering focused or global cwd"] = function()
	child.lua([[
		MK("repo_a/.git")
		TOUCH("repo_b/go.mod")
		local fa = TOUCH("repo_a/sub/a.lua")
		local fb = TOUCH("repo_b/pkg/b.go")
		PR.setup()
		vim.cmd.edit(fa)
		B2 = vim.fn.bufadd(fb)
		vim.fn.bufload(B2)
	]])
	local home = child.lua_get("HOME")
	eq(child.lua_get("vim.fn.getcwd()"), home .. "/repo_a")
	eq(child.lua_get("vim.uv.cwd()"), home .. "/repo_a")
	eq(child.lua_get("vim.fn.getcwd(-1, -1)"), home .. "/repo_a")
	eq(child.lua_get("vim.fn.getcwd(-1, -1, B2)"), home .. "/repo_b")
	eq(child.lua_get("vim.fn.haslocaldir(-1, -1, B2)"), 1)
end

T[":enew followed by :saveas applies :bcd and global fallback via BufFilePost"] = function()
	child.lua([[
		TOUCH("mono/svc/go.mod")
		PR.setup()
		vim.cmd.enew()
		BEFORE_CWD = vim.fn.getcwd()
		BEFORE_LOCAL = vim.fn.haslocaldir(-1, -1, 0)
		vim.cmd("silent saveas " .. vim.fn.fnameescape(HOME .. "/mono/svc/new.go"))
		SAVED_BUF = vim.api.nvim_get_current_buf()
		vim.cmd.enew()
		vim.api.nvim_set_current_buf(SAVED_BUF)
	]])
	local launch = child.lua_get("LAUNCH")
	local want = child.lua_get("HOME") .. "/mono/svc"
	eq(child.lua_get("BEFORE_CWD"), launch)
	eq(child.lua_get("BEFORE_LOCAL"), 0)
	eq(child.lua_get("vim.fn.haslocaldir(-1, -1, SAVED_BUF)"), 1)
	eq(child.lua_get("vim.fn.getcwd()"), want)
	eq(child.lua_get("vim.fn.getcwd(-1, -1)"), want)
end

T["path containing spaces and special chars resolves and applies :bcd cleanly"] = function()
	child.lua([[
		MK("my repo #1/.git")
		local f = TOUCH("my repo #1/sub dir/file.lua")
		PR.setup()
		vim.cmd.edit(vim.fn.fnameescape(f))
		BUF = vim.api.nvim_get_current_buf()
	]])
	local want = child.lua_get("HOME") .. "/my repo #1"
	eq(child.lua_get("PR.resolve(BUF)"), want)
	eq(child.lua_get("vim.fn.getcwd()"), want)
	eq(child.lua_get("vim.uv.cwd()"), want)
	eq(child.lua_get("vim.fn.getcwd(-1, -1)"), want)
	eq(child.lua_get("vim.fn.haslocaldir(-1, -1, BUF)"), 1)
end

T["overbroad guard: .git at $HOME returns nil and skips :bcd"] = function()
	child.lua([[
		MK(".git")
		local f = TOUCH("plain/f.lua")
		PR.setup()
		vim.cmd.edit(f)
		BUF = vim.api.nvim_get_current_buf()
	]])
	eq(child.lua_get("PR.resolve(BUF) == nil"), true)
	eq(child.lua_get("vim.fn.haslocaldir(-1, -1, BUF)"), 0)
	eq(child.lua_get("vim.fn.getcwd()"), child.lua_get("LAUNCH"))
end

T["overbroad guard: .git at ancestor of $HOME returns nil and skips :bcd"] = function()
	child.lua([[
		vim.fn.mkdir(BASE .. "/.git", "p")
		local f = TOUCH("plain/f.lua")
		PR.setup()
		vim.cmd.edit(f)
		BUF = vim.api.nvim_get_current_buf()
	]])
	eq(child.lua_get("PR.resolve(BUF) == nil"), true)
	eq(child.lua_get("vim.fn.haslocaldir(-1, -1, BUF)"), 0)
	eq(child.lua_get("vim.fn.getcwd()"), child.lua_get("LAUNCH"))
end

T["unnamed buffer (:enew) returns nil/false and leaves haslocaldir == 0"] = function()
	child.lua([[
		PR.setup()
		vim.cmd.enew()
		BUF = vim.api.nvim_get_current_buf()
	]])
	eq(child.lua_get("PR.resolve(BUF) == nil"), true)
	eq(child.lua_get("PR.apply(BUF)"), false)
	eq(child.lua_get("vim.fn.haslocaldir(-1, -1, BUF)"), 0)
end

T["special buffer (buftype=nofile) returns nil/false and leaves haslocaldir == 0"] = function()
	child.lua([[
		MK("repo/.git")
		PR.setup()
		BUF = vim.api.nvim_create_buf(true, true)
		vim.bo[BUF].buftype = "nofile"
		vim.api.nvim_buf_set_name(BUF, HOME .. "/repo/scratch")
	]])
	eq(child.lua_get("PR.resolve(BUF) == nil"), true)
	eq(child.lua_get("PR.apply(BUF)"), false)
	eq(child.lua_get("vim.fn.haslocaldir(-1, -1, BUF)"), 0)
end

return T

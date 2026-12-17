-- Boundary and behavioral tests for lua/tools/project_root.lua (Neovim 0.13 `:bcd`
-- + global `:cd` fallback via `DirChanged` + equal-priority `vim.fs.root()`
-- + `lsp_root.overbroad()`). Uses a fake $HOME and launch directory under tempname().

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

T["background bufload neither clobbers focused/global cwd nor fires DirChanged, and applies on enter"] = function()
	child.lua([[
		MK("repo_a/.git")
		TOUCH("repo_b/go.mod")
		local fa = TOUCH("repo_a/sub/a.lua")
		local fb = TOUCH("repo_b/pkg/b.go")
		local fb2 = TOUCH("repo_b/pkg/b2.go")
		PR.setup()
		vim.cmd.edit(fa)
		DC_COUNT = 0
		vim.api.nvim_create_autocmd("DirChanged", {
			callback = function() DC_COUNT = DC_COUNT + 1 end,
		})
		B2 = vim.fn.bufadd(fb)
		vim.fn.bufload(B2)
		B3 = vim.fn.bufadd(fb2)
		vim.fn.bufload(B3)
		APPLIED_B3 = PR.apply(B3)
	]])
	local home = child.lua_get("HOME")
	eq(child.lua_get("DC_COUNT"), 0)
	eq(child.lua_get("vim.fn.getcwd()"), home .. "/repo_a")
	eq(child.lua_get("vim.uv.cwd()"), home .. "/repo_a")
	eq(child.lua_get("vim.fn.getcwd(-1, -1)"), home .. "/repo_a")
	eq(child.lua_get("APPLIED_B3"), true)
	eq(child.lua_get("vim.fn.getcwd(-1, -1, B3)"), home .. "/repo_b")
	eq(child.lua_get("vim.fn.haslocaldir(-1, -1, B3)"), 1)

	child.lua("vim.cmd('buffer ' .. B2)")
	eq(child.lua_get("vim.fn.haslocaldir(-1, -1, B2)"), 1)
	eq(child.lua_get("vim.fn.getcwd()"), home .. "/repo_b")
	eq(child.lua_get("vim.fn.getcwd(-1, -1)"), home .. "/repo_b")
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

T["terminal and toggleterm buffers do not bind :bcd or hijack global fallback"] = function()
	child.lua([[
		MK("repo_a/.git")
		MK("repo_b/.git")
		local fa = TOUCH("repo_a/a.lua")
		local fb = TOUCH("repo_b/b.lua")
		PR.setup()
		vim.cmd.edit(fa)
		vim.cmd("terminal echo hi")
		B_TERM = vim.api.nvim_get_current_buf()
		B_TOGGLE = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_set_current_buf(B_TOGGLE)
		vim.fn.jobstart({ "sh", "-c", "echo toggle" }, { term = true })
		vim.cmd.edit(fb)
		vim.cmd("buffer " .. B_TERM)
		CWD_TERM = vim.fn.getcwd()
		GLOBAL_TERM = vim.fn.getcwd(-1, -1)
		vim.cmd("buffer " .. B_TOGGLE)
		CWD_TOGGLE = vim.fn.getcwd()
		GLOBAL_TOGGLE = vim.fn.getcwd(-1, -1)
	]])
	local repo_b = child.lua_get("HOME") .. "/repo_b"
	eq(child.lua_get("vim.fn.haslocaldir(-1, -1, B_TERM)"), 0)
	eq(child.lua_get("vim.fn.haslocaldir(-1, -1, B_TOGGLE)"), 0)
	eq(child.lua_get("CWD_TERM"), repo_b)
	eq(child.lua_get("GLOBAL_TERM"), repo_b)
	eq(child.lua_get("CWD_TOGGLE"), repo_b)
	eq(child.lua_get("GLOBAL_TOGGLE"), repo_b)
end

T["deleted project directory clears stale auto :bcd without throwing E344"] = function()
	child.lua([[
		MK("wt_del/.git")
		MK("repo_b/.git")
		local fdel = TOUCH("wt_del/x.lua")
		local fb = TOUCH("repo_b/b.lua")
		PR.setup()
		vim.cmd.edit(fdel)
		B_DEL = vim.api.nvim_get_current_buf()
		vim.cmd.edit(fb)
		vim.fn.delete(HOME .. "/wt_del", "rf")
		SWITCH_OK, SWITCH_ERR = pcall(vim.cmd, "buffer " .. B_DEL)
	]])
	local repo_b = child.lua_get("HOME") .. "/repo_b"
	eq(child.lua_get("SWITCH_OK"), true)
	eq(child.lua_get("vim.fn.haslocaldir(-1, -1, B_DEL)"), 0)
	eq(child.lua_get("vim.fn.getcwd()"), repo_b)
end

T[":saveas outside any project clears buffer-local :bcd"] = function()
	child.lua([[
		MK("repo_a/.git")
		MK("repo_b/.git")
		MK("outside")
		local fa = TOUCH("repo_a/a.lua")
		local fb = TOUCH("repo_b/b.lua")
		PR.setup()
		vim.cmd.edit(fa)
		B_SAVE = vim.api.nvim_get_current_buf()
		vim.cmd("silent saveas " .. vim.fn.fnameescape(HOME .. "/outside/a.lua"))
		LOCAL_AFTER_SAVEAS = vim.fn.haslocaldir(-1, -1, B_SAVE)
		vim.cmd.edit(fb)
		vim.cmd("buffer " .. B_SAVE)
		CWD_AFTER_REPO_B = vim.fn.getcwd()
		vim.cmd.cd(HOME .. "/outside")
		CWD_AFTER_MANUAL_CD = vim.fn.getcwd()
	]])
	local home = child.lua_get("HOME")
	eq(child.lua_get("LOCAL_AFTER_SAVEAS"), 0)
	eq(child.lua_get("CWD_AFTER_REPO_B"), home .. "/repo_b")
	eq(child.lua_get("CWD_AFTER_MANUAL_CD"), home .. "/outside")
end

T["manual :bcd and :bcd! overrides survive :edit! reload and buffer switches"] = function()
	child.lua([[
		MK("repo_a/.git")
		MK("repo_b/.git")
		MK("custom")
		local fa = TOUCH("repo_a/a.lua")
		local fb = TOUCH("repo_b/b.lua")
		PR.setup()
		vim.cmd.edit(fa)
		BA = vim.api.nvim_get_current_buf()
		vim.cmd.bcd(HOME .. "/custom")
		vim.cmd("edit!")
		AFTER_RELOAD_BCD = vim.fn.getcwd()
		vim.cmd.edit(fb)
		vim.cmd("buffer " .. BA)
		AFTER_SWITCH_BCD = vim.fn.getcwd()
		vim.cmd("bcd!")
		vim.cmd.cd(LAUNCH)
		vim.cmd("edit!")
		AFTER_RELOAD_UNSET_LOCAL = vim.fn.haslocaldir(-1, -1, BA)
		AFTER_RELOAD_UNSET_CWD = vim.fn.getcwd()
	]])
	local home = child.lua_get("HOME")
	local launch = child.lua_get("LAUNCH")
	eq(child.lua_get("AFTER_RELOAD_BCD"), home .. "/custom")
	eq(child.lua_get("AFTER_SWITCH_BCD"), home .. "/custom")
	eq(child.lua_get("AFTER_RELOAD_UNSET_LOCAL"), 0)
	eq(child.lua_get("AFTER_RELOAD_UNSET_CWD"), launch)
end

T["manual :bcd immediately updates getcwd(0) for Snacks picker without leaving buffer"] = function()
	child.lua([[
		MK("repo_a/.git")
		MK("custom")
		local fa = TOUCH("repo_a/a.lua")
		PR.setup()
		vim.cmd.edit(fa)
		vim.cmd.bcd(HOME .. "/custom")
	]])
	local custom = child.lua_get("HOME") .. "/custom"
	eq(child.lua_get("vim.fn.getcwd(0)"), custom)
	eq(child.lua_get("vim.fn.getcwd(-1, -1)"), custom)
end

T["opening a directory or BufReadCmd image buffer switches cwd to project root"] = function()
	child.lua([[
		-- Mirror lua/core/options.lua: disable Neovim 0.13 built-in nvim.dir so it does
		-- not overwrite :bcd with the raw subdirectory path in the minimal test child.
		pcall(vim.api.nvim_del_augroup_by_name, "nvim.dir")
		TOUCH("repo_img/Makefile")
		local fpng = TOUCH("repo_img/arch.png")
		MK("repo_dir/.git")
		MK("repo_dir/sub")
		vim.api.nvim_create_autocmd("BufReadCmd", {
			pattern = "*.png",
			callback = function(ev)
				vim.bo[ev.buf].filetype = "image"
				vim.bo[ev.buf].modifiable = false
			end,
		})
		PR.setup()
		vim.cmd.edit(fpng)
		CWD_IMG = vim.fn.getcwd()
		vim.fn.chdir(LAUNCH, "global")
		vim.cmd.edit(HOME .. "/repo_dir/sub")
		CWD_DIR = vim.fn.getcwd()
	]])
	local home = child.lua_get("HOME")
	eq(child.lua_get("CWD_IMG"), home .. "/repo_img")
	eq(child.lua_get("CWD_DIR"), home .. "/repo_dir")
end

T["project marker created after buffer open is detected on next BufEnter without :edit"] = function()
	child.lua([[
		MK("other/.git")
		local fother = TOUCH("other/o.lua")
		local flate = TOUCH("late_go/cmd/main.go")
		MK("mono/.git")
		local fsvc = TOUCH("mono/svc/main.go")
		PR.setup()

		-- Rootless file -> go.mod created later
		vim.cmd.edit(flate)
		B_LATE = vim.api.nvim_get_current_buf()
		LATE_BEFORE_LOCAL = vim.fn.haslocaldir(-1, -1, B_LATE)
		vim.cmd.edit(fother)
		TOUCH("late_go/go.mod")
		vim.cmd("buffer " .. B_LATE)
		LATE_AFTER_CWD = vim.fn.getcwd()

		-- Monorepo file -> nested go.mod created later
		vim.cmd.edit(fsvc)
		B_SVC = vim.api.nvim_get_current_buf()
		SVC_BEFORE_CWD = vim.fn.getcwd()
		vim.cmd.edit(fother)
		TOUCH("mono/svc/go.mod")
		vim.cmd("buffer " .. B_SVC)
		SVC_AFTER_CWD = vim.fn.getcwd()
	]])
	local home = child.lua_get("HOME")
	eq(child.lua_get("LATE_BEFORE_LOCAL"), 0)
	eq(child.lua_get("LATE_AFTER_CWD"), home .. "/late_go")
	eq(child.lua_get("SVC_BEFORE_CWD"), home .. "/mono")
	eq(child.lua_get("SVC_AFTER_CWD"), home .. "/mono/svc")
end

T["DirChanged fires on initial :edit, :buffer switch, window switch, and manual :bcd"] = function()
	child.lua([[
		MK("repo_a/.git")
		MK("repo_b/.git")
		MK("custom")
		local fa = TOUCH("repo_a/a.lua")
		local fb = TOUCH("repo_b/b.lua")
		EXPLORER_CWD = LAUNCH
		vim.api.nvim_create_autocmd("DirChanged", {
			callback = function(ev) EXPLORER_CWD = ev.file end,
		})
		PR.setup()

		vim.cmd.edit(fa)
		BA = vim.api.nvim_get_current_buf()
		AFTER_EDIT_A = EXPLORER_CWD

		vim.cmd.edit(fb)
		AFTER_EDIT_B = EXPLORER_CWD

		vim.cmd("buffer " .. BA)
		AFTER_BUFFER_A = EXPLORER_CWD

		WIN_A = vim.api.nvim_get_current_win()
		vim.cmd.vsplit(fb)
		AFTER_VSPLIT_B = EXPLORER_CWD

		vim.api.nvim_set_current_win(WIN_A)
		AFTER_WIN_A = EXPLORER_CWD

		vim.cmd.bcd(HOME .. "/custom")
		AFTER_MANUAL_BCD = EXPLORER_CWD
	]])
	local home = child.lua_get("HOME")
	eq(child.lua_get("AFTER_EDIT_A"), home .. "/repo_a")
	eq(child.lua_get("AFTER_EDIT_B"), home .. "/repo_b")
	eq(child.lua_get("AFTER_BUFFER_A"), home .. "/repo_a")
	eq(child.lua_get("AFTER_VSPLIT_B"), home .. "/repo_b")
	eq(child.lua_get("AFTER_WIN_A"), home .. "/repo_a")
	eq(child.lua_get("AFTER_MANUAL_BCD"), home .. "/custom")
end

return T

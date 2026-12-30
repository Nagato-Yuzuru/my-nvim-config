-- lua/tools/nix_toolchain.lua：缺失提示的三种环境 + locked_settings 的启用条件。
-- 表达式本身要真 Nix 才能求值，这里只断言 lock 内容被正确嵌入。

local T = MiniTest.new_set()
local eq = MiniTest.expect.equality

---@param bins string[] 伪 PATH 上存在的程序
---@return string?
local function message_with(bins)
	local dir = vim.fn.tempname()
	vim.fn.mkdir(dir, "p")
	for _, bin in ipairs(bins) do
		local path = vim.fs.joinpath(dir, bin)
		vim.fn.writefile({ "#!/bin/sh" }, path)
		vim.fn.setfperm(path, "rwxr-xr-x")
	end
	local saved = vim.env.PATH
	vim.env.PATH = dir
	local ok, msg = pcall(require("tools.nix_toolchain").missing_message)
	vim.env.PATH = saved
	assert(ok, msg)
	return msg
end

T["no nix: silent"] = function() eq(message_with({}), nil) end

T["nix without nixd: prints the install command"] = function()
	local msg = assert(message_with({ "nix" }))
	eq(msg:find("nix profile install nixpkgs#nixd", 1, true) ~= nil, true)
end

T["nix with nixd: silent"] = function() eq(message_with({ "nix", "nixd" }), nil) end

---@param lock string? flake.lock 内容；nil = 没有该文件
---@param trusted boolean
---@return table?
local function settings_for(lock, trusted)
	local root = vim.fn.tempname()
	vim.fn.mkdir(root, "p")
	if lock then
		vim.fn.writefile({ lock }, vim.fs.joinpath(root, "flake.lock"), "b")
	end
	local saved = vim.secure.read
	-- 真实的 read 会弹确认框并写用户的 trust 数据库
	vim.secure.read = function(path) return trusted and vim.fn.readblob(path) or nil end
	local ok, res = pcall(require("tools.nix_toolchain").locked_settings, root)
	vim.secure.read = saved
	assert(ok, res)
	return res
end

T["without a flake.lock nixd keeps its defaults"] = function()
	eq(require("tools.nix_toolchain").locked_settings(nil), nil)
	eq(settings_for(nil, true), nil)
end

T["an untrusted flake.lock is not used"] = function() eq(settings_for("{}", false), nil) end

T["a trusted lock feeds both nixpkgs and nixos options, escaped as a Nix string"] = function()
	local s = assert(settings_for([[{"a":"b\\c${d}%s"}]], true))
	local literal = [["{\"a\":\"b\\\\c\${d}%s\"}"]]
	eq(s.nixpkgs.expr:find(literal, 1, true) ~= nil, true)
	eq(s.options.nixos.expr:find(literal, 1, true) ~= nil, true)
end

return T

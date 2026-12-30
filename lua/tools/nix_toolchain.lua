-- Nix 工具链：nixd 的安装提示 + 按项目生成的 nixd settings。
--
-- 静态层（treesitter / nixfmt / statix / deadnix）不依赖 Nix，始终可用；nixd 要对
-- nixpkgs 求值，只能随 Nix 安装，所以没有 Nix 的机器上缺 nixd 属正常，不提示。

local M = {}

M.INSTALL_HINT = "nix profile install nixpkgs#nixd"

---@return string? 有 Nix 却缺 nixd 时的提示；否则 nil
function M.missing_message()
	if vim.fn.executable("nix") ~= 1 or vim.fn.executable("nixd") == 1 then
		return nil
	end
	return "[nix] nixd not found — LSP disabled.\nInstall, then restart nvim:\n  " .. M.INSTALL_HINT
end

-- 锁定的 nixpkgs 源码路径。直接读 flake.lock 而不用 builtins.getFlake：后者会对仓库
-- 自己的 outputs 求值。没有名为 nixpkgs 的直接 input（或它是 follows）时用 <nixpkgs>。
-- %s = flake.lock 内容的 Nix 字符串字面量。
local LOCKED_NIXPKGS = [[(let
  lock = builtins.fromJSON %s;
  ref = lock.nodes.${lock.root}.inputs.nixpkgs or null;
in if builtins.isString ref then builtins.fetchTree lock.nodes.${ref}.locked else <nixpkgs>)]]

---@param s string
---@return string Nix 字符串字面量
local function nix_string(s)
	local escaped = s:gsub('[\\"]', "\\%0"):gsub("%${", "\\${")
	return '"' .. escaped .. '"'
end

-- 让补全用项目锁定的 nixpkgs 版本；没有 flake.lock 或用户不信任它时返回 nil，沿用 nixd 默认的 <nixpkgs>。
---@param root string? 项目根（绝对路径）
---@return table? nixd settings 的 nixpkgs / options 两段
function M.locked_settings(root)
	local lock = root and vim.fs.joinpath(root, "flake.lock")
	if not lock or not vim.uv.fs_stat(lock) then
		return nil
	end
	-- lock 能把 nixpkgs 指向任意代码，nixd 会对它求值，所以先经用户信任（按内容哈希记住）。
	-- 嵌入已信任的内容而不是路径，免得 Nix 再读时文件已变。
	local contents = vim.secure.read(lock)
	if type(contents) ~= "string" then
		return nil
	end
	local nixpkgs = LOCKED_NIXPKGS:format(nix_string(contents))
	return {
		nixpkgs = { expr = ("import %s { }"):format(nixpkgs) },
		options = {
			nixos = {
				-- 目标是远程 Linux 服务器，平台不取本机的 currentSystem
				expr = ('(import "${%s}/nixos/lib/eval-config.nix" { system = "x86_64-linux"; modules = [ ]; }).options'):format(
					nixpkgs
				),
			},
		},
	}
end

return M

-- 语言域：Nix —— nixd 的 enablement 探测 + 缺失提示（无插件）。
-- 分层与提示条件见 tools/nix_toolchain.lua；flake.nix / flake.lock 的 ft 是内置的。

require("tools.lang_registry").register("nix", {
	lsp = { nixd = { probe = "nixd" } },
})

vim.api.nvim_create_autocmd("FileType", {
	group = vim.api.nvim_create_augroup("UserNixToolchain", { clear = true }),
	pattern = "nix",
	callback = function()
		if vim.env.NO_AUTO_INSTALL == "1" then
			return
		end
		local msg = require("tools.nix_toolchain").missing_message()
		if msg then
			vim.notify_once(msg, vim.log.levels.WARN)
		end
	end,
})

return {}

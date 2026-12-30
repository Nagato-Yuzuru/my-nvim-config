-- nixd：Nix LSP。随 Nix 安装，PATH 上有才 enable（probe 在 plugins/lang/nix.lua）。
return {
	cmd = { "nixd" },
	filetypes = { "nix" },
	root_markers = { "flake.nix", ".git" },
	settings = {
		nixd = {
			diagnostic = {
				-- 未使用的绑定由 deadnix 报（没有 nixd 时也可用），这里关掉重复的
				suppress = {
					"sema-unused-def-let",
					"sema-unused-def-lambda-noarg-formal",
					"sema-unused-def-lambda-witharg-formal",
					"sema-unused-def-lambda-witharg-arg",
				},
			},
		},
	},
	-- nixd 经 workspace/configuration 拉取 settings，此时尚未发生，改 client.settings 即生效
	on_init = function(client)
		local locked = require("tools.nix_toolchain").locked_settings(client.root_dir)
		if locked then
			client.settings = vim.tbl_deep_extend("force", client.settings, { nixd = locked })
		end
	end,
}

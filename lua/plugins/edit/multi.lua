-- 键位对齐 .ideavimrc multiple-cursors 配置；作为 parity 入口保留。
-- 基于 Neovim 0.13 原生 "nvim.multicursor" extmark 命名空间，引擎实现在
-- lua/tools/multicursor.lua；<C-LeftMouse> 直接使用 0.13 内建映射（:help mcursor-mouse）。

vim.api.nvim_create_autocmd("User", {
	group = vim.api.nvim_create_augroup("UserMulticursor", { clear = true }),
	pattern = "VeryLazy",
	once = true,
	callback = function() require("tools.multicursor").setup() end,
})

return {}

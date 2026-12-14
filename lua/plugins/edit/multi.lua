-- 键位对齐 .ideavimrc multiple-cursors 配置；作为 parity 入口保留。
-- 锚点放置与恢复直接使用 Neovim 0.13 内建 Q / {Visual}Q / zq / q= / gQ / g<C-a>；
-- 增量选词、逐行克隆、]Q/[Q 跳转与 <A-LeftMouse> 桥接在 lua/tools/multicursor.lua。

vim.api.nvim_create_autocmd("User", {
	group = vim.api.nvim_create_augroup("UserMulticursor", { clear = true }),
	pattern = "VeryLazy",
	once = true,
	callback = function() require("tools.multicursor").setup() end,
})

return {}

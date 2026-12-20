return {
	{
		"windwp/nvim-ts-autotag",
		event = "InsertEnter",
		-- 改标签名时同步改配对标签靠本插件的 enable_rename（默认开，走 treesitter，
		-- 不依赖 LSP）。内建的 vim.lsp.linked_editing_range 做的是同一件事（tsc 对
		-- tsx 通告了 linkedEditingRangeProvider），故不启用，免得一处改名两边各改一次。
		opts = { enable = true },
	},
}

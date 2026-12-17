-- 全局 LSP 配置：capabilities / enable / LspAttach keymaps
-- 所有 per-server 配置在顶层 lsp/*.lua，由 vim.lsp.enable() 自动加载。
-- 例外：rust-analyzer 由 rustaceanvim 接管（见 plugins/lang/rust.lua），不在
-- vim.lsp.enable 列表里，顶层也没有 lsp/rust_analyzer.lua。
--
-- 加载契约：本模块通过 init.lua 在 lazy.setup() **之后** require 并调
-- M.setup()。所有 LSP 相关、需等 VeryLazy 时机的工作（caps 注入 / mason 装
-- 日常档工具链 / 默认键清理）集中由 register_lsp_verylazy_hooks 注册的同一个
-- callback 按顺序跑。

local M = {}

-- 构造与项目里所有 LSP 客户端共享的 capabilities：
--   * blink.cmp 的补全 caps（强制 require —— 装不进来是真故障，不 pcall 吞掉）
--   * nvim-ufo 要求的 lineFoldingOnly（否则 jsonls / yamlls 等服务端不会返回 foldingRange）
-- 同时被下面的 VeryLazy `vim.lsp.config("*", ...)` 和 rustaceanvim 的
-- `server.capabilities`（在 plugins/lang/rust.lua）复用 —— 避免两份独立的
-- caps 构造逻辑。rustaceanvim 自己 `vim.lsp.start()` 启动 rust-analyzer，
-- **不**走 `vim.lsp.config("*")`，所以必须显式塞 caps 进去。
---@return lsp.ClientCapabilities
function M.make_capabilities()
	local caps = vim.tbl_deep_extend(
		"force",
		vim.lsp.protocol.make_client_capabilities(),
		require("blink.cmp").get_lsp_capabilities()
	)
	caps.textDocument = caps.textDocument or {}
	caps.textDocument.foldingRange = {
		dynamicRegistration = false,
		lineFoldingOnly = true,
	}
	return caps
end

-- pyright / basedpyright 的 textDocument/rename 结果里，TextEdit 带了
-- annotationId 却不附顶层 changeAnnotations 映射——违反 LSP 规范：
-- AnnotatedTextEdit 的 annotationId 必须能在 changeAnnotations 里查到。
-- Neovim 0.12（PR #34508）起 apply_text_edits 对此 hard assert：
--   "change_annotations must be provided for annotated text edits"
-- 于是 <leader>rn（inc-rename）和原生 vim.lsp.buf.rename 全部炸掉。上游判定
-- 为服务端 bug、不在 Neovim 侧兜（neovim/neovim#34731，status:blocked-external）。
--
-- 这里在边界把“引用了不存在 annotation 的 annotationId”抹掉，退化成普通
-- TextEdit。只动这一种违规：合规服务端（rust-analyzer 等带真 annotation +
-- needsConfirmation 的）因 changeAnnotations[id] 存在，原样放过。
---@param workspace_edit lsp.WorkspaceEdit
---@return boolean repaired 是否抹掉过至少一个孤儿 annotationId
function M.repair_unannotated_edits(workspace_edit)
	local ca = workspace_edit.changeAnnotations
	local repaired = false
	local function strip(edits)
		for _, e in ipairs(edits or {}) do
			if e.annotationId and not (ca and ca[e.annotationId]) then
				e.annotationId = nil
				repaired = true
			end
		end
	end
	-- documentChanges 既含 TextDocumentEdit（有 .edits），也含 create/rename/
	-- delete 文件操作（无 .edits）；strip 对 nil 安全，自动跳过后者。
	for _, change in ipairs(workspace_edit.documentChanges or {}) do
		strip(change.edits)
	end
	-- changes 是 uri -> TextEdit[] 的老式映射（无 documentChanges 时才有）。
	for _, edits in pairs(workspace_edit.changes or {}) do
		strip(edits)
	end
	return repaired
end

-- 关掉 Neovim 0.11+ 内核自带的 gr*/gO LSP 默认键。
-- 我们已有 gd/gi/gD + <leader>rn/<leader>ca/<leader>vs 等价物（见下方
-- setup_lsp_attach_keymaps 里的 g* / <leader>r* / <leader>ca 绑定），留着只会
-- 让 `gr`（Trouble references, 见 plugins/ui/trouble.lua）每次都要等
-- timeoutlen 消歧。
-- 注意：这些默认是 **全局** 映射（:nmap gr 输出无 `@` 标记），删除时
-- 不能传 { buffer = ... }。pcall 兜底，因为不同 nvim 版本 gr* 集合会变
-- （grx codelens 是 0.11 后期才加的）。
local function clear_default_lsp_keymaps()
	for _, lhs in ipairs({ "grn", "gra", "grr", "gri", "grt", "grx" }) do
		pcall(vim.keymap.del, "n", lhs)
	end
	pcall(vim.keymap.del, "x", "gra")
	pcall(vim.keymap.del, "n", "gO")
end

-- VeryLazy hook：LSP 相关、需等 lazy 把基础插件装好才能跑的工作（caps 注入 /
-- mason 装日常档 / 清理默认键）集中在这一个 callback 里，顺序见下方数字注释。
local function register_lsp_verylazy_hooks()
	vim.api.nvim_create_autocmd("User", {
		pattern = "VeryLazy",
		once = true,
		callback = function()
			-- 1. 全局 capabilities（VeryLazy 时 blink.cmp 已加载）
			vim.lsp.config("*", { capabilities = M.make_capabilities() })

			-- 2. Mason 装齐日常档工具链（不阻塞启动；mason 在此前由 plugins/lsp/core.lua
			--    的 eager-loaded spec 完成 require + setup；按需档归 FileType 触发）
			require("tools.mason_ensure").ensure_daily()

			-- 3. 关掉内核默认 gr*/gO 键（详见 clear_default_lsp_keymaps）
			clear_default_lsp_keymaps()
		end,
	})
end

-- Hover popup buffer 内把 K 绑为关闭 popup：
-- 默认 hover popup 没挂 LspAttach，K 会回落到 keywordprg（:help，见
-- core/options.lua），popup 里按 K 跳出一个 no-help 提示并不直觉。更符合
-- 直觉的是"再按一次 K 关掉 popup"。
-- hover popup 里另绑 <C-q> 固定到侧边文档面板（tools/docs_panel.lua）。
local function patch_hover_close()
	local orig = vim.lsp.util.open_floating_preview
	vim.lsp.util.open_floating_preview = function(contents, syntax, opts, ...)
		local bufnr, winid = orig(contents, syntax, opts, ...)
		if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
			vim.keymap.set("n", "K", function()
				if winid and vim.api.nvim_win_is_valid(winid) then
					vim.api.nvim_win_close(winid, true)
				end
			end, { buffer = bufnr, silent = true, desc = "Close hover popup" })
			if opts and opts.focus_id == "textDocument/hover" then
				vim.keymap.set("n", "<C-q>", function()
					if winid and vim.api.nvim_win_is_valid(winid) then
						require("tools.docs_panel").pin(winid)
					end
				end, { buffer = bufnr, silent = true, desc = "Pin docs to side panel" })
			end
		end
		return bufnr, winid
	end
end

-- 修复 pyright/basedpyright 不合规的 annotated workspace edit（详见
-- M.repair_unannotated_edits 注释 / neovim/neovim#34731）。inc-rename 用自己的
-- handler 直接调 vim.lsp.util.apply_workspace_edit、绕过 vim.lsp.handlers，
-- 故只能在 util 这层 wrap——handler 覆盖盖不到它；原生 rename 也走这里。
local function patch_workspace_edit()
	local orig_apply_ws = vim.lsp.util.apply_workspace_edit
	vim.lsp.util.apply_workspace_edit = function(workspace_edit, position_encoding, ...)
		if workspace_edit and M.repair_unannotated_edits(workspace_edit) then
			vim.notify_once(
				"[lsp] 收到不合规的 annotated workspace edit（annotationId 无对应 "
					.. "changeAnnotations，多半是 pyright/basedpyright），已退化为普通 "
					.. "TextEdit；参见 neovim/neovim#34731。",
				vim.log.levels.WARN
			)
		end
		return orig_apply_ws(workspace_edit, position_encoding, ...)
	end
end

-- 启用 LSP servers：两份声明式清单，不再有手写探测分支——
--   1. install plane：tools/mason_ensure.lua 的 LSP_TOOLS（mason 系；rust_analyzer
--      因 external_owner = "rustaceanvim" 被自动剔除）
--   2. language plane：tools/lang_registry.lua（plugins/lang/<x>.lua 顶层注册的
--      PATH / 工具链探测系 server + 进程内 server）
-- 探测不过的不 enable——缺后端时不挂、不刷 client-quit；装好后重启一次 nvim 生效
-- （探测结果由各工具链模块缓存，session 内不做热重载，场景不值得）。

-- 外部进程 server 的 enable：统一为"未自定义 root_dir"的 server 注入散文件/
-- $HOME-safe 行为——没 marker 命中时走 single-file（on_dir(nil)）+ cmd cwd 钉到
-- cache 空目录，防 ruff/ty/lua_ls 这类服务器把 $HOME 当 fallback workspace。
-- 自定义了 root_dir 的（denols / oxlint / tsc 的互斥逻辑）会被跳过。
---@param names string[]
local function enable_external(names)
	require("tools.lsp_root").apply_safe_defaults(names)
	vim.lsp.enable(names)
end

-- 函数探测的 server 等它的 filetype 首次出现才探测、通过才 enable（为什么推迟见
-- lang_registry 的 LangLspSpec.probe）。在 FileType 回调里 enable 仍会挂上触发它
-- 的那个 buffer：vim.lsp.enable 在 did_filetype() 为真时自己补发一轮 FileType。
---@param server LangDeferredLsp
local function enable_on_first_filetype(server)
	local function enable()
		if not server.probe() then
			return
		end
		if server.in_process then
			vim.lsp.enable(server.name)
		else
			enable_external({ server.name })
		end
	end
	local filetypes = (vim.lsp.config[server.name] or {}).filetypes
	if not filetypes or #filetypes == 0 then
		-- 没声明 filetypes 的 server 对所有 buffer 生效，没有"首次出现"可等
		enable()
		return
	end
	vim.api.nvim_create_autocmd("FileType", {
		group = vim.api.nvim_create_augroup("UserLspDeferredEnable." .. server.name, { clear = true }),
		pattern = filetypes,
		once = true,
		callback = enable,
	})
end

local function enable_servers()
	local native_servers = require("tools.mason_ensure").lsp_servers_for_native_enable()
	local registry = require("tools.lang_registry")
	local lang_servers = registry.enabled_lsp_servers()

	enable_external(vim.list_extend(vim.list_extend({}, native_servers), lang_servers.external))

	-- 进程内 server（lang_registry 的 in_process 条目，如 golangci_fix）：无外部
	-- 二进制，不进 apply_safe_defaults——那套 root/cwd 防御只对外部进程有意义。
	vim.lsp.enable(lang_servers.in_process)

	for _, server in ipairs(registry.deferred_lsp_servers()) do
		enable_on_first_filetype(server)
	end
end

-- LspAttach: 快捷键 + inlay hints
local function setup_lsp_attach_keymaps()
	vim.api.nvim_create_autocmd("LspAttach", {
		group = vim.api.nvim_create_augroup("UserLspKeymaps", { clear = true }),
		callback = function(args)
			local bufnr = args.buf
			local client = vim.lsp.get_client_by_id(args.data.client_id)
			local map = function(mode, lhs, rhs, desc)
				vim.keymap.set(mode, lhs, rhs, { buffer = bufnr, noremap = true, silent = true, desc = desc })
			end
			-- Only register a keymap if the attached server supports the method.
			local map_if = function(method, mode, lhs, rhs, desc)
				if client and client:supports_method(method) then
					map(mode, lhs, rhs, desc)
				end
			end

			pcall(function() vim.lsp.inlay_hint.enable(true, { bufnr = bufnr }) end)

			-- K 必须显式绑定：ftplugin（如 racket.vim 把 K 映射到 raco docs）在
			-- FileType 时先跑，会把 Neovim 0.11 的默认覆盖掉。LspAttach 在 FileType
			-- 之后触发，这里显式 set 就能盖回来。
			map("n", "K", vim.lsp.buf.hover, "LSP: Hover")
			-- hover 浮窗可见时 <C-q> 固定到侧边面板，否则仍是原生块选（同 <C-v>）
			map(
				"n",
				"<C-q>",
				function() require("tools.docs_panel").pin_or_fallback() end,
				"LSP: Pin docs to side panel"
			)
			-- racket-langserver 对手动触发（Invoked）返回 null——只有 blink 在输入
			-- 触发字符（space / ) / ]）时的 auto-trigger 有签名提示。
			-- #lang sicp 完全没有签名提示：server 不支持该方言的 signatureHelp。
			map("i", "<C-k>", vim.lsp.buf.signature_help, "LSP: Signature Help")
			-- Navigation: g* follows community defaults (mirrors .ideavimrc §Navigation).
			-- gd: Goto Definition    | gD: Goto Type Definition
			-- gi: Goto Implementation | gr: References (Trouble UI, see ui/trouble.lua)
			-- gb: Goto Super (base)
			-- Note: gD overrides vim.lsp.buf.declaration — declaration is rarely
			--       distinct from definition for our stack; type-def is more useful.
			map("n", "gd", vim.lsp.buf.definition, "Goto Definition")
			map("n", "gD", vim.lsp.buf.type_definition, "Goto Type Definition")
			-- gi / gb 的方向拆分见 tools/hierarchy_nav.lua
			map("n", "gi", function() require("tools.hierarchy_nav").implementation() end, "Goto Implementation")
			map("n", "gb", function() require("tools.hierarchy_nav").super() end, "Goto Super (base)")
			-- Refactor 命名空间。原则："LSP 能做的优先 LSP；LSP 无键级粒度时 refactoring.nvim 补"。
			--   refactoring.nvim → <leader>r{m,v,f}（treesitter，extract 三连）
			--   LSP code action  → <leader>r{e,r,s,M} + <leader>R + <leader>ca
			--   inc-rename.nvim  → <leader>rn（plugins/lsp/inc-rename.lua）
			--   智能调度       → <leader>rl LSP-first 自动 fallback 到 refactoring.nvim
			--                    inline_var（绑定见 plugins/edit/refactoring.lua）
			--
			-- LSP 标准 CodeActionKind 只有 4 层：
			-- refactor / refactor.extract / refactor.inline / refactor.rewrite。
			--
			-- 故意不绑（parity 原则：IdeaVim 有但 nvim 无对应物的键**留空**，
			-- 避免同键不同义打架肌肉记忆）：
			--   <leader>r{c,f,p,i,d,j}（IntroduceConstant / IntroduceField /
			--   IntroduceParameter / ExtractInterface / SafeDelete /
			--   ConvertPythonToJupyter）
			-- 想用 treesitter 路线的 inline / extract-to-file：
			--   `:Refactor inline_var` / `inline_func` / `extract_func_to_file`
			--
			-- <leader>rs / rM 走 LSP refactor.rewrite / refactor.move——server 支持
			-- 度参差（tsserver / ruff / rust-analyzer 较全；gopls 部分；很多语言无），
			-- 不支持时弹 "No code actions available"，是预期行为。
			local refactor_kind = function(only)
				return function() vim.lsp.buf.code_action({ context = { only = only, diagnostics = {} } }) end
			end
			-- <leader>rn 由 inc-rename.nvim 处理（plugins/lsp/inc-rename.lua）
			map_if(
				"textDocument/codeAction",
				{ "n", "x" },
				"<leader>re",
				refactor_kind({ "refactor.extract" }),
				"Refactor: Extract …"
			)
			-- <leader>rl 由 plugins/edit/refactoring.lua 接管为 LSP-first + treesitter
			-- 自动 fallback 调度器；这里不再绑（buffer-local 会盖全局）。
			map_if(
				"textDocument/codeAction",
				{ "n", "x" },
				"<leader>rs",
				refactor_kind({ "refactor.rewrite" }),
				"Refactor: Rewrite / change signature"
			)
			map_if(
				"textDocument/codeAction",
				{ "n", "x" },
				"<leader>rM",
				refactor_kind({ "refactor.move" }),
				"Refactor: Move to file"
			)
			map_if(
				"textDocument/codeAction",
				{ "n", "x" },
				"<leader>rr",
				refactor_kind({ "refactor" }),
				"Refactor: All …"
			)
			-- <leader>R 是 IdeaVim 的 RefactoringMenu，和 <leader>rr 实质同一个入口；
			-- 两个都保留以对齐 .ideavimrc（IdeaVim 那边也是双键并存）。
			map_if(
				"textDocument/codeAction",
				{ "n", "x" },
				"<leader>R",
				refactor_kind({ "refactor" }),
				"Refactor: All …"
			)
			map("n", "<leader>ca", vim.lsp.buf.code_action, "Code Action")
			-- <A-CR>:同一入口，对齐 JetBrains 原生 Alt-Enter（ShowIntentionActions，
			-- IDE 侧无需 IdeaVim 映射，见 .ideavimrc §Refactoring）。终端链路依赖
			-- Opt 被当作 Alt 发送——Ghostty `macos-option-as-alt = left` → 仅左 Opt；
			-- tmux 传统 ESC+CR 编码即可，不需要 extended-keys。
			map("n", "<A-CR>", vim.lsp.buf.code_action, "Code Action (IDE Alt-Enter)")
			-- Codelens：运行光标行的 lens（gopls test runner / rustaceanvim Run|Debug /
			-- tsc references/implementations / clangd parameters 等）。对应上游默认键里已禁用的
			-- `grx`（见 clear_default_lsp_keymaps）。
			-- IdeaVim 侧无对应键——JetBrains 的 lens 走 gutter 图标 + IDE Run/Debug 快捷键
			-- (Shift+F10 等)，不通过 IdeaVim mapping。这是 CLAUDE.md 允许的"genuinely
			-- nvim-only"非对称项。
			map_if("textDocument/codeLens", "n", "<leader>cl", vim.lsp.codelens.run, "Run Code Lens")

			-- Codelens 刷新：0.13+ 起 vim.lsp.codelens.enable 接管调度（runtime 内部
			-- 走 nvim_buf_attach + debounced automatic_request，覆盖打开 / 编辑 /
			-- 重载等修改契机）。`refresh` 已 deprecated（runtime
			-- lua/vim/lsp/codelens.lua L545，目标 0.13.0）。
			if client and client:supports_method("textDocument/codeLens") then
				vim.lsp.codelens.enable(true, { bufnr = bufnr })
			end
		end,
	})
end

-- Semantic token vs treesitter injection 冲突的外科修复：
-- 默认 priority 下 `@lsp.type.string.<ft>`（125）会盖住 treesitter 注入
-- 的内嵌语言高亮（100），让 `# language=xxx` / 类似机制注入的代码看不到
-- 子语言着色。把这一组单独清空（无 fg/bg），其他 LSP token——deprecated
-- 删除线、参数 vs 局部变量、类型 vs 实例等——仍按 125 正常工作。
-- 普通字符串由 treesitter 的 `@string.<lang>` 在 100 兜底着色。
local function fix_semantic_string_tokens()
	vim.api.nvim_create_autocmd("LspAttach", {
		group = vim.api.nvim_create_augroup("UserLspClearStringToken", { clear = true }),
		callback = function(args)
			local ft = vim.bo[args.buf].filetype
			if ft and ft ~= "" then
				vim.api.nvim_set_hl(0, "@lsp.type.string." .. ft, {})
			end
		end,
	})
end

-- promql 的运行时后端配置 / 工具链提示已随语言域迁往 plugins/lang/promql.lua。

function M.setup()
	register_lsp_verylazy_hooks()
	patch_hover_close()
	-- follow：固定后随光标刷新；false = 静态快照。运行时 :DocsPanelFollow 切换
	require("tools.docs_panel").setup({ follow = false })
	patch_workspace_edit()
	enable_servers()
	setup_lsp_attach_keymaps()
	fix_semantic_string_tokens()
end

return M

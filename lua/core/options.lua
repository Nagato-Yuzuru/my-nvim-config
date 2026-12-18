-- Set language and appearance

pcall(vim.cmd, "language messages en_US.UTF-8")
vim.opt.langmenu = "en_US.UTF-8"

vim.opt.mouse = "nvchr"
vim.opt.cursorline = true
vim.opt.number = true
vim.opt.termguicolors = true
vim.opt.showmode = false -- lualine 已显示 mode
vim.opt.ruler = false -- lualine 已显示位置
vim.opt.cmdheight = 0 -- noice 接管 cmdline，隐藏原生命令行区域

-- 全局浮窗边框：hover / signature help / 诊断浮窗等原生浮窗默认无边框（方角），
-- winborder 给所有"未显式指定 border"的浮窗统一加圆角，是边框风格的单一真相
-- （诊断浮窗的 border 由此处提供，见 core/diagnostic.lua）。各插件浮窗
-- （blink.cmp / goto-preview / snacks / noice / which-key / trouble 等）都显式
-- 设了自己的 border，winborder 只作用于未指定者，故不会双重边框。
vim.o.winborder = "rounded"

-- :s 增量预览 — 输入 :s/old/new 时实时高亮所有匹配并开 split 列出影响行，
-- <CR> 落地、<Esc> 取消。零依赖、原生 vim 正则不变。
vim.opt.inccommand = "split"

-- K 在非 LSP buffer / hover popup 里的 fallback：默认 :Man 对现代工具几乎必 miss
-- （ty/tsserver/gopls 等都不提供 man page），改走 :help 更契合我们的日常栈
vim.opt.keywordprg = ":help"

vim.opt.expandtab = true -- 将 Tab 键转换为空格
vim.opt.shiftwidth = 4 -- 设置缩进宽度为 4
vim.opt.softtabstop = 4 -- 设置 Tab 键行为为 4 个空格
vim.opt.tabstop = 4 -- 设置显示 Tab 的宽度为 4

-- 剪贴板不自动同步的决定（及 why）在 init.lua 顶部

-- + 寄存器：复制一律走 OSC 52，不按环境变量选 provider。
--
-- 剪贴板该落在用户眼前那台机器上，而只有此刻显示 nvim 的终端知道那是哪台。环境变量在 pane
-- 出生时就定死了：Rex / tmux 的 pane 在 server 本机建好、之后从别的机器连进来，pane 里没有
-- SSH_*，按环境猜会选中 pbcopy，内容进的是 server 的剪贴板。OSC 52 交给外层终端处理：
-- Ghostty 直写；tmux 需 set-clipboard on（tmux.conf.local），再转给 attach 着的客户端；
-- Rex 由 server 转给 client，写进 client 那台机器的剪贴板。
--
-- 粘贴读 nvim 所在机器的系统剪贴板，命令和探测顺序照 nvim 内置 provider；没有图形剪贴板
-- （无桌面的 Linux server）时读 unnamed 寄存器。远程连进来时读到的是 server 的剪贴板，
-- 眼前那台机器的剪贴板用终端自己的粘贴（Cmd-V、Rex prefix ]），nvim 按 bracketed paste 接收。
-- 不发 OSC 52 查询：Rex 不应答，nvim 会卡到 10 秒超时；终端肯应答时也多半每次弹框确认，
-- 因为查询能让终端里任何程序（包括远程 host 上的）读走剪贴板。
-- https://discord.com/channels/1546797889009881158/1568511121323991141
local osc52 = require("vim.ui.clipboard.osc52")
local function has(cmd) return vim.fn.executable(cmd) == 1 end
local paste
if has("pbpaste") then
	paste = { "pbpaste" }
elseif vim.env.WAYLAND_DISPLAY and has("wl-paste") then
	paste = { "wl-paste", "--no-newline" }
elseif vim.env.DISPLAY and has("xsel") then
	paste = { "xsel", "-o", "-b" }
elseif vim.env.DISPLAY and has("xclip") then
	paste = { "xclip", "-o", "-selection", "clipboard" }
else
	paste = function() return { vim.fn.getreg('"', 1, true), vim.fn.getregtype('"') } end
end
vim.g.clipboard = {
	name = "osc52-copy",
	copy = { ["+"] = osc52.copy("+"), ["*"] = osc52.copy("*") },
	paste = { ["+"] = paste, ["*"] = paste },
}

-- 行号颜色在 tokyonight on_highlights 中统一设置

-- yank / put 高亮：复制和粘贴的文本闪一下。Neovim 从不默认启用，需要自己把
-- TextYankPost / TextPutPost 接到 vim.hl.hl_op()（同 runtime example_init.lua 的
-- 建议做法）。IdeaVim 侧 `set highlightedyank` 只覆盖 yank，粘贴高亮是 nvim-only。
vim.api.nvim_create_autocmd({ "TextYankPost", "TextPutPost" }, {
	group = vim.api.nvim_create_augroup("UserOpHighlight", { clear = true }),
	callback = function() vim.hl.hl_op() end,
})

vim.g.loaded_netrw = 1
vim.g.loaded_netrwPlugin = 1
vim.g.loaded_nvim_dir_plugin = 1

-- filetype detection 归语言域：plugins/lang/<x>.lua 经 tools/lang_registry 注册，
-- init.lua 在 lazy.setup() 之后统一 apply（单点 vim.filetype.add，见 lang_registry
-- 头注释）。本文件不再持有任何 ft 条目。

-- diff
vim.opt.diffopt = {
	"internal",
	"filler", -- 显示空行以对齐
	"closeoff", -- 如果一个窗口关闭，同时也关闭 diff 模式
	"hiddenoff",
	"algorithm:histogram",
	"indent-heuristic", -- 优化缩进显示的逻辑
}

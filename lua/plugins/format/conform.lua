return {
	{
		"stevearc/conform.nvim",
		event = "BufWritePre",
		keys = {
			{
				"<leader>ff",
				function()
					local ft = vim.bo.filetype
					if ft == "python" then
						vim.lsp.buf.code_action({
							context = { only = { "source.fixAll.ruff" }, diagnostics = {} },
							apply = true,
						})
						vim.lsp.buf.code_action({
							context = { only = { "source.organizeImports.ruff" }, diagnostics = {} },
							apply = true,
						})
					elseif ft == "go" then
						-- golangci-lint 一键修全部：进程内 golangci_fix server 把上次 lint 攒下的
						-- SuggestedFixes 合并成一条 source.fixAll.golangci（tools/golangci_fix.lua），
						-- 与 python 分支的 source.fixAll.ruff 同形。不走 `golangci-lint run --fix`：
						-- 它无 stdin 模式、要对磁盘上的整个 package 跑、还会带外改写同包其它文件。
						vim.lsp.buf.code_action({
							context = { only = { require("tools.golangci_fix").FIXALL_KIND }, diagnostics = {} },
							apply = true,
						})
						-- gopls Organize Imports：删未用 import / 补缺失 import。`golangci-lint fmt`
						-- 只跑 formatters 块（gofumpt 不动 import），goimports 仅在无 .golangci.yml
						-- 的仓库兜底，所以这一步和 python 分支的 source.organizeImports.ruff 一样
						-- 显式发一次。
						vim.lsp.buf.code_action({
							context = { only = { "source.organizeImports" }, diagnostics = {} },
							apply = true,
						})
					elseif
						ft == "javascript"
						or ft == "javascriptreact"
						or ft == "typescript"
						or ft == "typescriptreact"
					then
						-- oxlint 一键修全部（= eslint 的 source.fixAll）。oxlint LSP 把 fixAll
						-- 暴露为工作区命令 oxc.fixAll（非 code-action kind），故走 exec_cmd。
						for _, client in ipairs(vim.lsp.get_clients({ bufnr = 0, name = "oxlint" })) do
							client:exec_cmd({
								title = "Apply Oxlint automatic fixes",
								command = "oxc.fixAll",
								arguments = { { uri = vim.uri.from_buf(0) } },
							})
						end
					end
					require("conform").format({ async = true, lsp_fallback = true })
				end,
				desc = "Format file",
			},
		},
		-- 不能用纯 `opts`：ts/js/markdown/go 的 picker 是本 config 里的局部闭包，
		-- 要看 buffer 路径运行时决定 formatter。接 opts 参数走形式，方便其它 spec
		-- 用 `optional = true` 增量扩展。
		config = function(_, opts)
			local conform = require("conform")

			-- 仓库声明的 formatter 优先，否则用默认（tools/repo_formatter.lua）。
			-- mdformat 安装：uv tool install mdformat --with mdformat-mkdocs --with mdformat-gfm --with mdformat-frontmatter
			local repo_first = require("tools.repo_formatter").picker
			local js_repo = repo_first({ "dprint", "oxfmt", "biome", "prettier", "deno_fmt" }, { "oxfmt" })

			-- go: 仓库声明 `.golangci.{yml,yaml,toml}` 时走 `golangci-lint fmt`，按仓库
			-- formatters 块（gofumpt / gci / golines / 自定义 import 分组）跑——保证
			-- 编辑器、CI、`make fmt` 走同一条链路，杜绝风格漂移。
			-- 否则 fallback 到 goimports（小仓库 / 临时脚本场景，至少把 import 排好）。
			-- gopls 那边的 `gofumpt = true` 已经关掉，避免 LSP fallback 路径绕过这个 picker。
			local function pick_go_formatter(bufnr)
				if vim.fs.root(bufnr, { ".golangci.yml", ".golangci.yaml", ".golangci.toml" }) then
					if vim.fn.executable("golangci-lint") == 1 then
						return { "golangci-lint" }
					end
				end
				return { "goimports" }
			end

			-- Runtime formatter 策略（本表自持）："这个 buffer 跑什么"归 conform，与
			-- install plane（tools/mason_ensure.lua 只登记"要装什么"）解耦——迁移前两个
			-- 事实共一张表，六个 ft 被上面的 picker 覆写、表值说谎；现在各说各的事实。
			-- Mason 系条目由 ensure_for_ft 按 ft 兜底安装；其余 formatter 的来路：
			--   d2 随 d2 CLI（brew）；tofu_fmt 调系统 `tofu fmt`（与 terraform fmt
			--   canonical 一致，.tofu/.tofuvars 的 ft 归并见 plugins/lang/opentofu.lua）；
			--   rustfmt 跟 rustup component；zigfmt 随 zig；swiftformat 由 mise 提供
			--  （aqua backend，钉进 mise.toml——Swift 系无可靠预编译包，不走 Mason）；
			--   meson 随 mise（缺失时 lsp_fallback 到 mesonlsp 内嵌的 formatter）；
			--   nixfmt 走 brew（Mason 只有 linux_x64 的二进制）；
			--   raco_fmt / schemat 装法见下方 formatters 声明与 scheme_toolchain 提示。
			-- conform 一律从 PATH 找，缺失时静默跳过。
			local formatters_by_ft = {
				lua = { "stylua" },
				python = { "ruff_format" },
				go = pick_go_formatter,
				sh = { "shfmt" },
				bash = { "shfmt" },
				zsh = { "shfmt" },
				json = js_repo,
				jsonc = js_repo,
				yaml = repo_first({ "dprint", "oxfmt", "prettier", "deno_fmt" }, { "oxfmt" }),
				markdown = repo_first({ "dprint", "oxfmt", "prettier", "mdformat", "deno_fmt" }, { "oxfmt" }),
				typescript = js_repo,
				typescriptreact = js_repo,
				javascript = js_repo,
				javascriptreact = js_repo,
				toml = repo_first({ "dprint", "taplo", "oxfmt" }, { "taplo" }),
				d2 = { "d2" },
				terraform = { "tofu_fmt" },
				["terraform-vars"] = { "tofu_fmt" },
				rust = { "rustfmt" },
				zig = { "zigfmt" },
				swift = { "swiftformat" },
				typst = { "typstyle" },
				racket = { "raco_fmt" },
				scheme = { "schemat" },
				meson = { "meson" },
				nix = { "nixfmt" },
			}

			conform.setup(vim.tbl_deep_extend("force", {
				formatters_by_ft = formatters_by_ft,
				formatters = {
					-- mdformat 默认校验 "格式化前后 HTML 渲染一致"，但歧义字符（列表中的裸 `*` 等）
					-- 会被合法地转义触发误报。--no-validate 跳过该检查；MkDocs / MDX 扩展语法
					-- 仍由对应插件正确保留。
					-- mdformat / deno_fmt / taplo：conform 内置没有 cwd；repo_formatter 靠 cwd 判断仓库是否声明。
					mdformat = {
						prepend_args = { "--no-validate" },
						cwd = require("conform.util").root_file({ ".mdformat.toml" }),
					},
					deno_fmt = {
						cwd = require("conform.util").root_file({ "deno.json", "deno.jsonc", "deno.lock" }),
					},
					taplo = {
						cwd = require("conform.util").root_file({ ".taplo.toml", "taplo.toml" }),
					},
					[require("tools.repo_formatter").SKIP] = require("tools.repo_formatter").skip_formatter,
					-- oxfmt 只认路径后缀不认 filetype，后缀对不上时补一个（tools/oxfmt_path.lua）。
					-- cwd 覆写掉 conform 内置里的 vite.config.{ts,js}（Vite+ 专用，普通 Vite 仓库会误判）。
					oxfmt = {
						cwd = require("conform.util").root_file({
							".oxfmtrc.json",
							".oxfmtrc.jsonc",
							"oxfmt.config.ts",
							"oxfmt.config.mts",
						}),
						args = function(_, ctx)
							local path =
								require("tools.oxfmt_path").stdin_filepath(ctx.filename, vim.bo[ctx.buf].filetype)
							return { "--stdin-filepath", path }
						end,
					},
					-- Scheme / Racket：两者都不在 conform 内置 formatter 列表里，手动声明。
					-- 安装路径：raco fmt 由 sorawee/fmt 提供（raco pkg install fmt），
					--          schemat 由 raymond-w-ko/schemat 提供（cargo install schemat）。
					-- 缺失时静默跳过（has_exec 在 lua/tools/scheme_toolchain.lua 会提示）。
					raco_fmt = {
						command = "raco",
						args = { "fmt", "-i", "$FILENAME" },
						stdin = false,
					},
					schemat = {
						command = "schemat",
						stdin = true,
					},
				},
				-- Autoformat kill-switch：
				--   :FormatDisable   → 全局关（vim.g.disable_autoformat）
				--   :FormatDisable!  → 仅当前 buffer 关（vim.b.disable_autoformat）
				--   :FormatEnable    → 重新打开（同时清掉当前 buffer 的局部开关）
				-- 场景：mkdocs / 特殊 MDX / 带 frontmatter 的 YAML 等，fmt 会改坏语法时。
				format_on_save = function(bufnr)
					if vim.g.disable_autoformat or vim.b[bufnr].disable_autoformat then
						return nil
					end
					local ft = vim.bo[bufnr].filetype
					if ft == "zsh" then
						return { lsp_fallback = false }
					end
					return { timeout_ms = 1000, lsp_fallback = true }
				end,
			}, opts or {}))
			vim.o.formatexpr = function() return require("conform").formatexpr() end

			vim.api.nvim_create_user_command("FormatDisable", function(args)
				if args.bang then
					vim.b.disable_autoformat = true
				else
					vim.g.disable_autoformat = true
				end
			end, {
				desc = "Disable autoformat-on-save (use ! for buffer-local)",
				bang = true,
			})
			vim.api.nvim_create_user_command("FormatEnable", function()
				vim.b.disable_autoformat = false
				vim.g.disable_autoformat = false
			end, { desc = "Re-enable autoformat-on-save" })
		end,
	},
}

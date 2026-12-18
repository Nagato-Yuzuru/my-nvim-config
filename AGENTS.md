# AGENTS.md

Personal Neovim config (`lazy.nvim`, all-Lua, Neovim 0.13+) paired with `.ideavimrc` (symlinked to `~/.ideavimrc`, live across all local JetBrains IDEs).

## Cross-editor Parity

Neovim (`lua/`) and JetBrains (`.ideavimrc`) are used interchangeably daily; code is the sole source of truth for bindings.

- When changing a keymap, plugin, or workflow on either side, search both (`rg` across `lua/` and `.ideavimrc`) and mirror the counterpart where an equivalent exists. Note that IdeaVim ignores `<localleader>`, so `.ideavimrc` hardcodes literal `,`.
- Record intentional asymmetries as comment blocks in the matching `.ideavimrc` section (enforced in review, not by automated keymap diffing).
- On IdeaVim upgrades, run `rg 'FORBIDDEN:' .ideavimrc` and recheck unblock conditions.

## Cross-file Contracts

- **Builtins and loaded suites first**: prefer Neovim 0.13+ builtins and `Snacks.nvim` (including all new pickers; `telescope.nvim` exists only for `gitignore.nvim` multi-select) over single-purpose plugins.
- **Keymaps**: set `desc` on every mapping — `lua/plugins/ui/which-key.lua` filters out entries where `desc == nil`. Standard code jumps live on `g*` (`<leader>n*` holds only jumps with no `g*` default); `<C-x>*` owns normal-mode buffer/tab/workspace chords while `<C-w>*` owns window splits (see `.ideavimrc` for the JetBrains `"Emacs Custom"` zero-`C-x` rule).
- **Native LSP (`lsp/<server>.lua`)**: use `vim.lsp.enable()` configs declaring `root_markers`. Do not call `lspconfig.setup()` or define `root_dir` directly — `lua/tools/lsp_root.lua` (`apply_safe_defaults`) silently overwrites `root_dir` unless the server is listed in its `SKIP` set.
- **Language tooling (two-plane model)**: when adding or changing a language, read the headers of both planes — `lua/tools/mason_ensure.lua` (central SSOT for Mason-managed binaries and daily vs on-demand install tiers) and `lua/tools/lang_registry.lua` (filetype detection and non-Mason / in-process LSPs registered top-level from `lua/plugins/lang/<x>.lua`). DAP adapters live in `dap/<adapter>.lua` (loaded by `lua/core/dap.lua`).
- **Auto-install guard**: every auto-installer must skip when `NO_AUTO_INSTALL=1` (`init.lua` sets it so Firenvim attaches within ~3s).
- **Treesitter query overrides** (`queries/<lang>/`, `after/queries/<lang>/`): start with `; extends`, and extend language support by mapping captures onto existing text-object keys rather than adding new keys.
- **Testable logic**: place reusable or non-trivial self-written logic in `lua/tools/*` with a `mini.test` spec in `tests/test_*.lua`.

## Verification

- Tests: `nvim --headless --noplugin -u tests/minimal_init.lua -c "lua MiniTest.run()"` (single file: `MiniTest.run_file('tests/test_<name>.lua')`)
- Lua lint: `selene init.lua lua/ lsp/ dap/ ftplugin/ tests/` (CI runs `selene .`)
- Formatting & hooks: `prek run --all-files` (tool versions pinned in `mise.toml`)

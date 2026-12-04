-- 仓库优先的 formatter 选择：仓库声明的优先；声明了但没装则不格式化；都没
-- 声明才用默认。"声明"= conform 该 formatter 的 cwd 找到了配置文件。

local M = {}

-- 空操作 formatter。返回 {} 不行：conform 会 fallback 到 LSP 格式化。
M.SKIP = "repo_formatter_skip"
M.skip_formatter = {
	meta = { description = "No-op: the repo's formatter is declared but not installed." },
	format = function(_, _, lines, callback) callback(nil, lines) end,
}

local JS = { "javascript", "javascriptreact", "typescript", "typescriptreact" }
local JSON = { "json", "jsonc" }

-- dprint 插件名 → ft。dprint 对没插件的文件原样输出，所以要按插件判断覆盖面。
local DPRINT_PLUGIN_FTS = {
	typescript = JS,
	json = JSON,
	markdown = { "markdown" },
	toml = { "toml" },
	pretty_yaml = { "yaml" },
	biome = vim.list_extend(vim.list_extend({}, JS), JSON),
	prettier = vim.list_extend(vim.list_extend({}, JS), { "json", "jsonc", "yaml", "markdown" }),
}

local DPRINT_CONFIGS = { "dprint.json", ".dprint.json", "dprint.jsonc", ".dprint.jsonc" }

---@param url string 如 https://plugins.dprint.dev/g-plane/pretty_yaml-v0.5.1.wasm
---@return string
local function dprint_plugin_name(url)
	local seg = url:match("([^/]+)$") or url
	seg = seg:gsub("@.*$", ""):gsub("%.wasm$", ""):gsub("%.json$", "")
	return seg:match("^(.-)%-v?%d") or seg
end

---@param root string dprint 配置所在目录
---@param ft string
---@return boolean
function M.dprint_covers(root, ft)
	for _, name in ipairs(DPRINT_CONFIGS) do
		local f = io.open(vim.fs.joinpath(root, name), "r")
		if f then
			local text = f:read("*a")
			f:close()
			-- JSONC：剥尾逗号，注释交给 skip_comments。
			text = text:gsub(",(%s*[%]}])", "%1")
			local ok, cfg = pcall(vim.json.decode, text, { skip_comments = true })
			-- 覆盖面未知时算仓库管：宁可不格式化，也不改仓库的文件。
			if not ok or type(cfg) ~= "table" or cfg.extends ~= nil then
				return true
			end
			for _, url in ipairs(cfg.plugins or {}) do
				if vim.list_contains(DPRINT_PLUGIN_FTS[dprint_plugin_name(url)] or {}, ft) then
					return true
				end
			end
			return false
		end
	end
	return true
end

-- 不覆盖当前 ft 的声明不算数。
local COVERS = { dprint = M.dprint_covers }

---@class repo_formatter.Probe
---@field root string? formatter 配置所在目录（conform 的 cwd）；nil = 仓库没声明
---@field available boolean 本机能否运行

---@class repo_formatter.Hit
---@field name string
---@field root string
---@field available boolean

---最近的配置胜出，同目录按候选顺序。
---@param candidates string[]
---@param ft string
---@param probe fun(name: string): repo_formatter.Probe
---@return repo_formatter.Hit?
function M.resolve(candidates, ft, probe)
	local best
	for _, name in ipairs(candidates) do
		local p = probe(name)
		local covers = COVERS[name]
		if p.root and (not covers or covers(p.root, ft)) then
			-- root 都是文件的祖先目录，越长越近。
			if not best or #p.root > #best.root then
				best = { name = name, root = p.root, available = p.available }
			end
		end
	end
	return best
end

local warned = {}

---生成 formatters_by_ft 的值。
---@param candidates string[] 可能由仓库声明的 formatter（conform 名）
---@param default string[] 我们自己的 formatter
---@return fun(bufnr: integer): string[]
function M.picker(candidates, default)
	return function(bufnr)
		local conform = require("conform")
		local hit = M.resolve(candidates, vim.bo[bufnr].filetype, function(name)
			local info = conform.get_formatter_info(name, bufnr)
			return { root = info.cwd, available = info.available }
		end)
		if not hit then
			return default
		end
		if hit.available then
			return { hit.name }
		end
		local key = hit.name .. "\0" .. hit.root
		if not warned[key] then
			warned[key] = true
			vim.notify(
				("%s declares %s, which is not installed; skipping format"):format(hit.root, hit.name),
				vim.log.levels.WARN
			)
		end
		return { M.SKIP }
	end
end

return M

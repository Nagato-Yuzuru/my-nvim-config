-- lua/tools/repo_formatter.lua：仓库声明的 formatter 优先，最近配置胜出。

local H = require("tests.helpers")
local child, hooks = H.new_child()

local T = MiniTest.new_set({ hooks = hooks })
local eq = MiniTest.expect.equality

-- probes: name → { root = ?, available = ? }；未列出的 = 仓库没声明。
local function resolve(candidates, ft, probes)
	return child.lua(
		[[local candidates, ft, probes = ...
		return require('tools.repo_formatter').resolve(candidates, ft, function(name)
			return probes[name] or { available = true }
		end)]],
		{ candidates, ft, probes }
	)
end

local function tmpdir() return child.lua_get("vim.fn.tempname()") end

local function write(path, text)
	child.lua(
		"local path, text = ...; vim.fn.mkdir(vim.fs.dirname(path), 'p'); vim.fn.writefile(vim.split(text, '\\n'), path)",
		{
			path,
			text,
		}
	)
end

local function covers(root, ft) return child.lua_get("require('tools.repo_formatter').dprint_covers(...)", { root, ft }) end

T["resolve"] = MiniTest.new_set()

T["resolve"]["仓库没声明任何候选：nil，交给默认"] = function()
	eq(resolve({ "prettier", "deno_fmt" }, "yaml", {}), vim.NIL)
	eq(resolve({}, "yaml", {}), vim.NIL)
end

T["resolve"]["离文件最近的配置胜出，不看候选顺序"] = function()
	local hit = resolve({ "prettier", "deno_fmt" }, "json", {
		prettier = { root = "/repo", available = true },
		deno_fmt = { root = "/repo/pkg/a", available = true },
	})
	eq(hit, { name = "deno_fmt", root = "/repo/pkg/a", available = true })
end

T["resolve"]["同一目录按候选顺序"] = function()
	local hit = resolve({ "biome", "prettier" }, "typescript", {
		prettier = { root = "/repo", available = true },
		biome = { root = "/repo", available = true },
	})
	eq(hit.name, "biome")
end

T["resolve"]["声明了但没装：仍返回该 formatter，available=false"] = function()
	local hit = resolve({ "dprint", "prettier" }, "typescript", {
		prettier = { root = "/repo", available = true },
		dprint = { root = "/repo/sub", available = false },
	})
	eq(hit, { name = "dprint", root = "/repo/sub", available = false })
end

T["resolve"]["dprint 不覆盖当前 ft：不算声明，继续看更远的配置"] = function()
	local dir = tmpdir()
	write(dir .. "/sub/dprint.json", [[{ "plugins": ["https://plugins.dprint.dev/json-0.19.4.wasm"] }]])
	local probes = {
		prettier = { root = dir, available = true },
		dprint = { root = dir .. "/sub", available = true },
	}
	eq(resolve({ "dprint", "prettier" }, "yaml", probes).name, "prettier")
	eq(resolve({ "dprint", "prettier" }, "json", probes).name, "dprint")
	eq(resolve({ "dprint" }, "yaml", { dprint = probes.dprint }), vim.NIL)
end

T["dprint_covers"] = MiniTest.new_set()

T["dprint_covers"]["按插件名判定覆盖面：带版本 / v 前缀 / 校验和 / 子路径"] = function()
	local dir = tmpdir()
	write(
		dir .. "/.dprint.jsonc",
		[[{
  // JSONC：注释与尾逗号都要能读
  "lineWidth": 100,
  "plugins": [
    "https://plugins.dprint.dev/typescript-0.95.11.wasm",
    "https://plugins.dprint.dev/g-plane/pretty_yaml-v0.5.1.wasm",
    "https://plugins.dprint.dev/exec-0.5.1.json@abc123",
  ],
}]]
	)
	eq(covers(dir, "typescriptreact"), true)
	eq(covers(dir, "yaml"), true)
	eq(covers(dir, "json"), false)
	eq(covers(dir, "markdown"), false)
end

T["dprint_covers"]["prettier 进程插件覆盖 js / json / yaml / markdown"] = function()
	local dir = tmpdir()
	write(dir .. "/dprint.json", [[{ "plugins": ["https://plugins.dprint.dev/prettier-0.46.1.json@deadbeef"] }]])
	eq(covers(dir, "markdown"), true)
	eq(covers(dir, "yaml"), true)
	eq(covers(dir, "toml"), false)
end

T["dprint_covers"]["无插件：什么都不覆盖"] = function()
	local dir = tmpdir()
	write(dir .. "/dprint.json", "{}")
	eq(covers(dir, "json"), false)
end

T["dprint_covers"]["覆盖面未知（extends / 解析失败）：按仓库管处理"] = function()
	local a, b = tmpdir(), tmpdir()
	write(a .. "/dprint.json", [[{ "extends": "https://example.com/base.json", "plugins": [] }]])
	write(b .. "/dprint.json", "{ not json")
	eq(covers(a, "yaml"), true)
	eq(covers(b, "yaml"), true)
end

return T

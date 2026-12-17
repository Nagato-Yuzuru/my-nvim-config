-- lua/tools/oxfmt_path.lua：按 filetype 修正 oxfmt 的 --stdin-filepath。

local H = require("tests.helpers")
local child, hooks = H.new_child()

local T = MiniTest.new_set({ hooks = hooks })
local eq = MiniTest.expect.equality

local function path(filename, ft)
	return child.lua_get("require('tools.oxfmt_path').stdin_filepath(...)", { filename, ft })
end

T["后缀已匹配 filetype 时原样返回"] = function()
	eq(path("/p/package.json", "json"), "/p/package.json")
	eq(path("/p/a.yml", "yaml"), "/p/a.yml")
	eq(path("/p/Cargo.toml", "toml"), "/p/Cargo.toml")
	eq(path("/p/a.MJS", "javascript"), "/p/a.MJS")
end

T["jsonc 的 .json 文件原样传：不换 parser，与 CLI/CI 一致"] = function()
	eq(path("/p/tsconfig.json", "jsonc"), "/p/tsconfig.json")
	eq(path("/p/.eslintrc", "jsonc"), "/p/.eslintrc.jsonc")
end

T["setfiletype 后后缀对不上：补规范后缀，目录不变"] = function()
	eq(path("/p/app.conf", "yaml"), "/p/app.conf.yaml")
	eq(path("/p/notes.txt", "markdown"), "/p/notes.txt.md")
	eq(path("/p/a.js", "typescript"), "/p/a.js.ts")
	eq(path("/p/Cargo.lock", "toml"), "/p/Cargo.lock.toml")
end

T["无后缀 dotfile / 目录名带点"] = function()
	eq(path("/p/.babelrc", "json"), "/p/.babelrc.json")
	eq(path("/p.d/Dockerfile", "yaml"), "/p.d/Dockerfile.yaml")
end

T["未命名 buffer 给个占位文件名"] = function() eq(path("", "jsonc"), "stdin.jsonc") end

T["oxfmt 之外的 filetype 不动"] = function() eq(path("/p/a.conf", "lua"), "/p/a.conf") end

return T

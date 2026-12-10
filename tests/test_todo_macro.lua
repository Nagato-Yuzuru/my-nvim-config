-- tools/todo_macro.at 的正反例。

local H = require("tests.helpers")
local child, hooks = H.new_child()

local T = MiniTest.new_set({ hooks = hooks })
local eq = MiniTest.expect.equality

local function setbuf(lines, ft)
	child.api.nvim_buf_set_lines(0, 0, -1, false, lines)
	child.bo.filetype = ft or "rust"
	if (ft or "rust") == "rust" then
		child.lua('vim.treesitter.get_parser(0, "rust"):parse()')
	end
end

-- 0-based (row, col)
local function at(row, col) return child.lua_get(("require('tools.todo_macro').at(0, %d, %d)"):format(row, col)) end

T["bare todo macro"] = function()
	setbuf({ "fn f() -> u8 {", "    todo!()", "}" })
	eq(at(1, 4), true) -- t
	eq(at(1, 7), true) -- o（宏名内任一列）
	eq(at(1, 8), false) -- !
	eq(at(1, 2), false) -- 缩进
end

T["todo macro with message and brackets"] = function()
	setbuf({ 'fn f() { todo!("later"); }', "fn g() { todo![]; }" })
	eq(at(0, 9), true)
	eq(at(1, 9), true)
end

T["path-qualified todo macro counts by its name segment"] = function()
	setbuf({ "fn f() { std::todo!() }", "fn g() { todo::m!() }" })
	eq(at(0, 9), false) -- std
	eq(at(0, 14), true) -- todo
	eq(at(1, 9), false) -- todo 是 path 段，宏是 m
end

T["other identifiers named todo are not macros"] = function()
	setbuf({ "fn f() { let todo = 1; todo(); unimplemented!() }" })
	eq(at(0, 13), false) -- let todo
	eq(at(0, 23), false) -- todo() 函数调用
	eq(at(0, 31), false) -- 别的宏
end

T["non-rust buffer is never a macro"] = function()
	setbuf({ "todo!()" }, "markdown")
	eq(at(0, 0), false)
end

return T

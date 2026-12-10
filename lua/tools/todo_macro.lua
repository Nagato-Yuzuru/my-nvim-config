-- 判断位置是否落在 Rust todo 宏（`todo!()` / `std::todo!()`）的宏名上。
-- todo-comments 用它把 todo 宏当 TODO 处理，与 IDEA 一致。

local M = {}

---@param node TSNode
---@return boolean
local function names_todo_macro(node)
	local parent = node:parent()
	-- std::todo!：todo 必须是末段（`todo::x!` 不算）
	if parent and parent:type() == "scoped_identifier" then
		if parent:field("name")[1] ~= node then
			return false
		end
		node, parent = parent, parent:parent()
	end
	return parent ~= nil and parent:type() == "macro_invocation" and parent:field("macro")[1] == node
end

--- 0-based (row, col) 是否落在 Rust todo 宏的宏名上。
---@param buf integer
---@param row integer
---@param col integer
---@return boolean
function M.at(buf, row, col)
	if vim.bo[buf].filetype ~= "rust" then
		return false
	end
	local ok, node = pcall(vim.treesitter.get_node, { bufnr = buf, pos = { row, col }, lang = "rust" })
	if not ok or not node or node:type() ~= "identifier" then
		return false
	end
	return vim.treesitter.get_node_text(node, buf) == "todo" and names_todo_macro(node)
end

return M

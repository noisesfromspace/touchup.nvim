local M = {}

local api = vim.api

local query

---Render code block backgrounds for a range. Marks are persistent; init.lua
---clears and re-renders them only when the buffer or viewport changes.
function M.render(ns, bufnr, start_row, end_row, root)
	if not query then
		query = vim.treesitter.query.parse("markdown", "(fenced_code_block) @block")
	end

	for _, node in query:iter_captures(root, bufnr, start_row, end_row) do
		local srow, _, erow = node:range()
		api.nvim_buf_set_extmark(bufnr, ns, srow, 0, {
			end_row = erow,
			hl_group = "TouchupCodeBlock",
			hl_eol = true,
		})
		-- A closed fold line is drawn with Folded and ignores the range mark, so
		-- the block's first line carries its own line highlight. Separately, not
		-- on the range mark: with `end_row`, Vim applies line_hl_group to the
		-- line after the range too.
		if srow >= start_row and srow < end_row then
			api.nvim_buf_set_extmark(bufnr, ns, srow, 0, { line_hl_group = "TouchupCodeBlock" })
		end
	end
end

return M

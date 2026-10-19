local M = {}

local api = vim.api

local folds = require("touchup.folds")

local query

---Render block quote backgrounds for a range. Marks are persistent; init.lua
---clears and re-renders them only when the buffer or viewport changes.
function M.render(ns, bufnr, start_row, end_row, root)
	if not query then
		query = vim.treesitter.query.parse("markdown", "(block_quote) @quote")
	end

	for _, node in query:iter_captures(root, bufnr, start_row, end_row) do
		local srow, _, erow = node:range()
		api.nvim_buf_set_extmark(bufnr, ns, srow, 0, {
			end_row = erow,
			hl_group = "TouchupQuote",
			hl_eol = true,
			-- A closed fold is drawn with Folded, not with this mark.
			line_hl_group = folds.line_hl(bufnr, srow, "TouchupQuote"),
		})
	end
end

return M

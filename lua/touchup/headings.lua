local M = {}

local api = vim.api

local query

---Whether an atx heading is an H1 or H2 (the only levels that get underlines).
local function underlined(node)
	for child in node:iter_children() do
		local t = child:type()
		if t == "atx_h1_marker" or t == "atx_h2_marker" then
			return true
		end
	end
	return false
end

---Render heading underlines for a range. The underline covers only the heading
---text (the `inline` child), so it starts after the "#" instead of underlining
---the marker too. Marks are persistent; init.lua clears and re-renders them
---only when the buffer or viewport changes.
function M.render(ns, bufnr, start_row, end_row, root)
	if not query then
		query = vim.treesitter.query.parse("markdown", "(atx_heading) @heading")
	end

	for _, node in query:iter_captures(root, bufnr, start_row, end_row) do
		if underlined(node) then
			for child in node:iter_children() do
				if child:type() == "inline" then
					local srow, scol, _, ecol = child:range()
					api.nvim_buf_set_extmark(bufnr, ns, srow, scol, {
						end_col = ecol,
						hl_group = "TouchupHeadingUnderline",
						priority = 160,
					})
				end
			end
		end
	end
end

return M

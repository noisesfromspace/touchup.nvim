local M = {}

local api = vim.api

---Close folds are drawn as a single line by Vim, and that line takes its
---highlight from `Folded` -- not from the extmarks covering the hidden lines.
---A window highlight namespace that flattens `Folded` (neogit sets it to
---NONE and never removes the namespace) therefore blanks a folded block even
---though its background mark is right there. `line_hl_group` is applied after
---the fold highlight, so it still paints.
---@param bufnr integer
---@param row integer 0-based row the mark starts at
---@param group string highlight group to paint the line with
---@return string? group when `row` is the first line of a closed fold
function M.line_hl(bufnr, row, group)
	for _, win in ipairs(api.nvim_list_wins()) do
		if api.nvim_win_get_buf(win) == bufnr then
			local ok, start = pcall(api.nvim_win_call, win, function()
				return vim.fn.foldclosed(row + 1)
			end)
			if ok and start == row + 1 then
				return group
			end
		end
	end
	return nil
end

return M

local M = {}
local api = vim.api
local query

function M.role(line)
	return line:match("^# @([%a]+)$")
end

---Style only actual Markdown headings, not lookalikes in fenced tool output.
function M.render(ns, bufnr, start_row, end_row, root)
	if not query then
		query = vim.treesitter.query.parse("markdown", "(atx_heading) @heading")
	end
	for _, node in query:iter_captures(root, bufnr, start_row, end_row) do
		local row = node:start()
		local line = api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ""
		local role = M.role(line)
		local group = role == "user" and "TouchupYapUser" or role == "assistant" and "TouchupYapAssistant"
		if group then
			api.nvim_buf_set_extmark(bufnr, ns, row, 0, {
				end_col = #line, hl_group = group, priority = 160, ephemeral = true,
			})
		end
	end
end

return M

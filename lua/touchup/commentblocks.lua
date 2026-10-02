local M = {}

local api = vim.api

-- Label highlight per comment type word (the `thinking` in
-- `<!-- pitel:thinking`). Types without an entry use TouchupCommentBlockLabel.
local type_hl = {
	thinking = "TouchupCommentBlockThinking",
	error = "TouchupCommentBlockError",
	tool = "TouchupCommentBlockTool",
	ui = "TouchupCommentBlockUi",
	usage = "TouchupCommentBlockUsage",
}

---Comment type word from the first line of an html_block:
---`<!-- pitel:thinking` or `<!-- yap:thinking` -> "thinking", `<!-- note` -> "note".
---Returns the type (without the harness prefix) plus the start/end columns
---of the label text, or nil for closers and non-comment lines.
function M.type_of(line)
	local _, e, label, prefix = line:find("^%s*<!%-%-%s*((%a+):%a+)")
	if (prefix == "pitel" or prefix == "yap") and label then
		return label:match(":(%a+)$"), e - #label + 1, e
	end
	local _, finish, generic = line:find("^%s*<!%-%-%s*(%a+)")
	if not generic then
		return nil
	end
	return generic, finish - #generic + 1, finish
end

---Find the closing `<!-- /pitel:tool` or `<!-- /yap:tool` line of a tool region.
---lines: full buffer lines (1-based), opener: 1-based opener line.
---Returns the 1-based closer line, or nil. Capped at the next `# @role`
---heading OUTSIDE a fenced code block or legacy `<!-- pitel:ui` comment
---(fenced results can contain `# @user` lines; a ``` inside a comment is
---not a fence) so an unclosed region cannot swallow the buffer.
local function fence_run(line)
	local ws = line:match("^%s*")
	if #ws > 3 then
		return nil
	end
	local rest = line:sub(#ws + 1)
	local c = rest:sub(1, 1)
	if c ~= "`" and c ~= "~" then
		return nil
	end
	local n = 0
	while rest:sub(n + 1, n + 1) == c do
		n = n + 1
	end
	if n < 3 then
		return nil
	end
	return c, n, rest:sub(n + 1)
end

function M.find_tool_end(lines, opener)
	local prefix = lines[opener]:match("^%s*<!%-%-%s*(%a+):tool")
	local fence -- open fence: { char, n }
	local in_comment = false -- legacy multi-line ui comment
	for i = opener + 1, #lines do
		local l = lines[i]
		if in_comment then
			if l:match("^%-%->%s*$") then
				in_comment = false
			end
		elseif fence then
			-- inside a fenced block: literal until a matching closer
			local c, n, tail = fence_run(l)
			if c == fence.char and n >= fence.n and tail:match("^%s*$") then
				fence = nil
			end
		elseif prefix and l:match("^%s*<!%-%-%s*/" .. prefix .. ":tool") then
			return i
		elseif l:match("^# @%a+%s*$") then
			return nil
		elseif prefix and l:match("^%s*<!%-%-%s*" .. prefix .. ":ui%s*$") then
			in_comment = true -- legacy multi-line ui: raw until `-->`
		else
			local c, n = fence_run(l)
			if c then
				fence = { char = c, n = n }
			end
		end
	end
	return nil
end

-- CommonMark starts an HTML block (type 2) at any `<!--`, so a wordless
-- block and a `<!-- /pitel:tool -->` closer are blocks too; they simply
-- carry no label.
local COMMENT = "^%s*<!%-%-"

---Last line covered by a comment block that starts on line i (1-based).
---A single-line comment ends on its own line; a multi-line one ends on the
---first line containing `-->`. The agent always emits that closer alone on
---a line, and neutralizes `-->` inside comment text, so the first `-->`
---reliably ends the block.
local function comment_end(lines, i, n)
	if lines[i]:find("%-%->") then
		return i
	end
	for j = i + 1, n do
		if lines[j]:find("%-%->") then
			return j
		end
	end
	return n
end

---Comment-region spans for a buffer's lines, in document order.
---
---Pure logic over the line list (1-based `lines`, as find_tool_end takes),
---so it is unit-testable without a parser. Each span is
---`{ srow, erow, ctype, lstart, lend }` where `srow` is the 0-based row of
---the block's first line (an extmark row) and `erow` is the 1-based index
---of its last covered line, which is at the same time the exclusive
---0-based end row — for a tool region that is its `<!-- /<prefix>:tool`
---closer. Tool spans additionally carry the header's last 1-based line
---(the result's first 0-based row) and whether the prefix is yap.
---
---A single forward pass: markers inside a fenced code block are literal
---(a `cat` of a tool result can contain `<!-- yap:tool`), a tool region
---is one span covering its header, result and ui subsection, and a legacy
---`<!-- pitel:ui` comment inside it is part of that span rather than a
---block of its own.
function M.spans(lines)
	local list = {}
	local n = #lines
	local fence -- open fence: { char, n }
	local i = 1
	while i <= n do
		local l = lines[i]
		if fence then
			local c, k, tail = fence_run(l)
			if c == fence.char and k >= fence.n and tail:match("^%s*$") then
				fence = nil
			end
		elseif l:match(COMMENT) then
			local ctype, lstart, lend = M.type_of(l)
			local erow
			if ctype == "tool" then
				erow = M.find_tool_end(lines, i) or comment_end(lines, i, n)
			else
				erow = comment_end(lines, i, n)
			end
			local header_end = ctype == "tool" and comment_end(lines, i, n) or nil
			list[#list + 1] = { i - 1, erow, ctype, lstart, lend, header_end, l:match("^%s*<!%-%-%s*yap:tool") ~= nil }
			i = erow
		else
			local c, k = fence_run(l)
			if c then
				fence = { char = c, n = k }
			end
		end
		i = i + 1
	end
	return list
end

---Span cache, keyed by buffer. The scanner is linear and independent of
---Tree-sitter. Never serve spans from an older changedtick: that made
---streamed/opened blocks disappear or retain the wrong extent until idle.
local cache = {} -- bufnr -> { tick, list }

---Drop a buffer's cached spans (called on BufDelete).
function M.clear(bufnr)
	cache[bufnr] = nil
end

local function current_spans(bufnr)
	local tick = api.nvim_buf_get_changedtick(bufnr)
	local c = cache[bufnr]
	if not c or c.tick ~= tick then
		local n = api.nvim_buf_line_count(bufnr)
		c = {
			tick = tick,
			list = M.spans(api.nvim_buf_get_lines(bufnr, 0, n, false)),
		}
		cache[bufnr] = c
	end
	return c.list
end

---Classify only known status lines in a yap tool result. The result's
---first line is a tool confirmation/error; an exit code is a trailing
---status before the closer or the optional ui diff.
function M.status_line(line, first, tail)
	if first then
		if line:match("^Successfully ") then return "TouchupToolSuccess" end
		if line:match("^error: ") then return "TouchupToolError" end
	end
	if tail then
		local code = line:match("^%[exit code (%d+)%]$") or line:match("^%[curl exit code (%d+)%]$")
		if code then return tonumber(code) == 0 and "TouchupToolSuccess" or "TouchupToolError" end
	end
end

---Render HTML comment backgrounds and (optionally) yap tool statuses.
---Both share the same cached span lookup, including for long tool regions.
function M.render(ns, bufnr, start_row, end_row, background, statuses)
	local spans = current_spans(bufnr)
	-- Find the first span whose exclusive end is past the viewport. Spans
	-- are ordered and non-overlapping, so earlier ones cannot be visible.
	local lo, hi = 1, #spans
	while lo <= hi do
		local mid = math.floor((lo + hi) / 2)
		if spans[mid][2] <= start_row then
			lo = mid + 1
		else
			hi = mid - 1
		end
	end
	for i = lo, #spans do
		local s = spans[i]
		if s[1] >= end_row then
			break
		end
		local srow, erow, ctype, lstart, lend = s[1], s[2], s[3], s[4], s[5]
		if erow > start_row and background ~= false then
			-- Clamp to the drawn range: ephemeral marks do not survive the
			-- redraw, so covering rows that are not being drawn only costs
			-- time. A region straddling the top of the window still gets its
			-- background (the mark starts at start_row).
			local a = srow < start_row and start_row or srow
			local b = erow > end_row and end_row or erow
			api.nvim_buf_set_extmark(bufnr, ns, a, 0, {
				end_row = b,
				hl_group = "TouchupCommentBlock",
				hl_eol = true,
				ephemeral = true,
			})

			-- Color the type word on the opener line, admonition-style.
			-- Only meaningful when the opener is drawn.
			if ctype and srow >= start_row and srow < end_row then
				api.nvim_buf_set_extmark(bufnr, ns, srow, lstart - 1, {
					end_col = lend,
					hl_group = type_hl[ctype] or "TouchupCommentBlockLabel",
					priority = 150,
					ephemeral = true,
				})
			end
		end
		if statuses and s[7] then
			local a = math.max(start_row, s[6]) -- header_end is the next line's 0-based row
			local b = math.min(end_row, erow - 1) -- exclude the closer
			if a < b then
				local lines = api.nvim_buf_get_lines(bufnr, a, b + 1, false)
				for row = a, b - 1 do
					local line = lines[row - a + 1]
					local next_line = lines[row - a + 2]
					local tail = next_line == "<!-- /yap:tool -->" or next_line == "<!-- yap:ui -->"
					local group = M.status_line(line, row == s[6], tail)
					if group then
						api.nvim_buf_set_extmark(bufnr, ns, row, 0, {
							end_col = #line, hl_group = group, priority = 160, ephemeral = true,
						})
					end
				end
			end
		end
	end
end

return M

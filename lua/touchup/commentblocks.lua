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

---Scan a tool region from its opener. Returns the 1-based closer line when the
---`<!-- /prefix:tool` closer is found, `"heading"` when a `# @role` heading
---stops the scan, or `"open"` when the buffer ends with the region unclosed.
local function tool_end_status(lines, opener)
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
			return "heading"
		elseif prefix and l:match("^%s*<!%-%-%s*" .. prefix .. ":ui%s*$") then
			in_comment = true -- legacy multi-line ui: raw until `-->`
		else
			local c, n = fence_run(l)
			if c then
				fence = { char = c, n = n }
			end
		end
	end
	return "open"
end

---Find the closing `<!-- /pitel:tool` or `<!-- /yap:tool` line of a tool region.
---lines: full buffer lines (1-based), opener: 1-based opener line.
---Returns the 1-based closer line, or nil. Capped at the next `# @role`
---heading OUTSIDE a fenced code block or legacy `<!-- pitel:ui` comment
---(fenced results can contain `# @user` lines; a ``` inside a comment is
---not a fence) so an unclosed region cannot swallow the buffer.
function M.find_tool_end(lines, opener)
	local status = tool_end_status(lines, opener)
	return type(status) == "number" and status or nil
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

---A tool region's end within a slice (the logic M.spans and scan_tail share):
---the closer line when found, else the buffer end for a still-open region (so
---streamed result lines stay inside the tool span instead of leaking out as
---top-level), else the header's `-->` for one terminated by a heading. Returns
---the 1-based slice index of the span's last line plus whether the region is
---still open (appending can still extend or close it).
local function tool_span_end(lines, i, n)
	local status = tool_end_status(lines, i)
	if type(status) == "number" then
		return status, false
	end
	if status == "open" then
		return n, true
	end
	-- "heading": final, unless a malformed header has no --> at all and the
	-- span reaches the end of the buffer.
	local erow = comment_end(lines, i, n)
	return erow, erow == n and not lines[n]:find("%-%->")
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
				erow = tool_span_end(lines, i, n)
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

---Scan a 1-based slice (`lines[1]` is buffer line `base`) and append the
---spans it finds to `out`, in absolute coordinates (the same shape M.spans
---produces). Returns the absolute 1-based line to resume from on the next
---append: one past the slice when the pass ends with no open construct, else
---the opener line of the comment/fence still open at the end of the buffer.
---Resuming there re-examines only the still-open tail, never the already
---settled history above it.
local function scan_tail(lines, base, out)
	local n = #lines
	local i = 1
	local fence -- open fence: { char, n }
	local fence_start -- absolute 1-based line of the open fence
	local resume = base + n
	while i <= n do
		local l = lines[i]
		if fence then
			local c, k, tail = fence_run(l)
			if c == fence.char and k >= fence.n and tail:match("^%s*$") then
				fence = nil
				fence_start = nil
			end
		elseif l:match(COMMENT) then
			local opener = base + i - 1
			local ctype, lstart, lend = M.type_of(l)
			local erow_slice
			local open
			if ctype == "tool" then
				erow_slice, open = tool_span_end(lines, i, n)
			else
				erow_slice = comment_end(lines, i, n)
				open = erow_slice == n and not lines[n]:find("%-%->")
			end
			local header_end_slice = ctype == "tool" and comment_end(lines, i, n) or nil
			out[#out + 1] = {
				opener - 1, base + erow_slice - 1, ctype, lstart, lend,
				header_end_slice and (base + header_end_slice - 1) or nil,
				l:match("^%s*<!%-%-%s*yap:tool") ~= nil,
			}
			i = erow_slice
			if open then
				-- The region is still open (no closer/terminator yet): resume
				-- at its opener so the next append re-examines it.
				resume = opener
			end
		else
			local c, k = fence_run(l)
			if c then
				fence = { char = c, n = k }
				fence_start = base + i - 1
			end
		end
		i = i + 1
	end
	if fence then
		resume = fence_start
	end
	return resume
end

---Span cache, keyed by buffer. The scanner is linear and independent of
---Tree-sitter. Never serve spans from an older changedtick: that made
---streamed/opened blocks disappear or retain the wrong extent until idle.
---
---The scan is append-aware: while a reply streams, yap only appends at the
---end of the buffer (one flush per ~30ms), so re-scanning the whole buffer
---on every changedtick is O(n) per flush and is what made large sessions
---stall. Instead only the tail that can change is re-examined (scan_tail);
---the settled history above it is kept. Non-append edits (deletions,
---:YapClear, in-place edits) are detected through a per-buffer on_lines
---listener and fall back to a full scan, which is correct and infrequent.
---A reload (`:e!`, autoread/checktime) replaces the text without an
---on_lines event and additionally detaches the listener, so it is tracked
---through on_reload/on_detach; missing those kept stale spans and made
---render throw `Invalid 'col': out of range` on the shorter new lines.
local cache = {} -- bufnr -> { tick, list, scanned, resume }
local line_count = {} -- bufnr -> line count after the last on_lines event
local nonappend = {} -- bufnr -> true when a non-append change happened since the last scan
local attached = {} -- bufnr -> true once on_lines is attached

---Track line changes so current_spans can tell a pure end-append (which only
---extends the tail) from an edit (which can move or change any earlier span).
local function ensure_attached(bufnr)
	if attached[bufnr] then
		return
	end
	attached[bufnr] = true
	line_count[bufnr] = api.nvim_buf_line_count(bufnr)
	-- Unknown history before the listener existed: force a full scan this pass.
	nonappend[bufnr] = true
	local ok = pcall(api.nvim_buf_attach, bufnr, false, {
		on_lines = function(_, _, _, firstline, lastline)
			local old = line_count[bufnr] or api.nvim_buf_line_count(bufnr)
			-- A pure append replaces the empty range just past the last line.
			if firstline ~= old or lastline ~= old then
				nonappend[bufnr] = true
			end
			-- Read the count directly: arithmetic (`old - lastline + new_lastline`)
			-- drifts on an emptied buffer, where nvim_buf_line_count reports 1 for
			-- the single empty "" line while the logical count is 0.
			line_count[bufnr] = api.nvim_buf_line_count(bufnr)
		end,
		on_reload = function()
			-- The whole buffer was replaced (on_lines never fires): every span
			-- may have moved, so force a full scan.
			nonappend[bufnr] = true
			line_count[bufnr] = api.nvim_buf_line_count(bufnr)
		end,
		on_detach = function()
			-- `:e!` detaches listeners; forget ours so the next scan re-attaches
			-- (and marks the unknown history as a full rescan).
			attached[bufnr] = nil
		end,
	})
	if not ok then
		attached[bufnr] = nil
	end
end

---Drop a buffer's cached spans and tracking (called on BufDelete). The
---on_lines listener dies with the buffer, so reset everything; this also
---guards against Neovim reusing the buffer number for a later buffer.
function M.clear(bufnr)
	cache[bufnr] = nil
	line_count[bufnr] = nil
	nonappend[bufnr] = nil
	attached[bufnr] = nil
end

---Drop only the scan cache (called on TouchupDisable). Keeps the listener
---attached: there is no nvim_buf_detach, and resetting `attached` here would
---attach a second listener on re-render, whose stale line count marks every
---pure append as an edit (defeating the incremental scan).
function M.reset(bufnr)
	cache[bufnr] = nil
	nonappend[bufnr] = nil
end

local function current_spans(bufnr)
	local tick = api.nvim_buf_get_changedtick(bufnr)
	local n = api.nvim_buf_line_count(bufnr)
	local c = cache[bufnr]
	if c and c.tick == tick then
		return c.list
	end
	ensure_attached(bufnr)
	if not c then
		c = { tick = tick, list = {}, scanned = 0, resume = 1 }
		cache[bufnr] = c
	end
	if nonappend[bufnr] or n < c.scanned then
		-- The buffer was edited (not merely appended to): earlier spans may
		-- have moved or changed extent, so restart from the top.
		c.list = {}
		c.scanned = 0
		c.resume = 1
	end
	local out = c.list
	local resume = c.resume
	-- Drop spans that begin at or after the resume line: an append can only
	-- extend or close the construct that was open at the previous end.
	while #out > 0 and out[#out][1] + 1 >= resume do
		out[#out] = nil
	end
	local lines = api.nvim_buf_get_lines(bufnr, resume - 1, n, false)
	c.resume = scan_tail(lines, resume, out)
	c.scanned = n
	c.tick = tick
	nonappend[bufnr] = nil
	return out
end

---Test/diagnostic accessor: the cached spans for a buffer, which must equal
---a fresh full scan. Not part of the plugin's public API.
function M._spans(bufnr)
	return current_spans(bufnr)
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
		local srow, erow, ctype = s[1], s[2], s[3]
		if erow > start_row and background ~= false then
			-- Clamp to the rendered range (viewport + margin): covering rows
			-- far off screen only costs extmark range bookkeeping. A region
			-- straddling the top of the window still gets its background (the
			-- mark starts at start_row).
			local a = srow < start_row and start_row or srow
			local b = erow > end_row and end_row or erow
			api.nvim_buf_set_extmark(bufnr, ns, a, 0, {
				end_row = b,
				hl_group = "TouchupCommentBlock",
				hl_eol = true,
			})

			-- A closed fold is drawn as a single line highlighted with Folded, and
			-- that line takes nothing from the mark covering the hidden rows. A
			-- separate single-row `line_hl_group` mark on the block's first line
			-- paints it with the block's own group instead. It must be a mark of
			-- its own: on a mark with `end_row`, Vim also applies line_hl_group at
			-- the end position -- the first column of the line after the range --
			-- which painted the blank line that separates two blocks and made
			-- consecutive blocks share one background. With the fold open the
			-- extra mark changes nothing: it covers exactly the line hl_eol above
			-- already covers.
			if srow >= start_row and srow < end_row then
				api.nvim_buf_set_extmark(bufnr, ns, srow, 0, { line_hl_group = "TouchupCommentBlock" })
			end

			-- Color the type word on the opener line, admonition-style.
			-- Only meaningful when the opener is drawn.
			if ctype and srow >= start_row and srow < end_row then
				-- Cached span columns can become stale if a buffer changes while a
				-- scheduled render is pending. Re-read the opener so the extmark
				-- always uses coordinates for the current line.
				local line = api.nvim_buf_get_lines(bufnr, srow, srow + 1, false)[1]
				local live_type, live_start, live_end
				if line then
					live_type, live_start, live_end = M.type_of(line)
				end
				if live_type == ctype then
					api.nvim_buf_set_extmark(bufnr, ns, srow, live_start - 1, {
						end_col = live_end,
						hl_group = type_hl[ctype] or "TouchupCommentBlockLabel",
						priority = 150,
					})
				end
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
							end_col = #line, hl_group = group, priority = 160,
						})
					end
				end
			end
		end
	end
end

return M

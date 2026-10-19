-- touchup.nvim test runner -- pure logic, no parsers or pty needed
--
-- Run: nvim --headless --clean '+lua vim.opt.rtp:prepend(".")' -l tests/run.lua

-- Disable JIT: CI kernel blocks mprotect (restricted kernel)

jit.off()

local failures = 0
local checks = 0

local function ok(cond, msg)
	checks = checks + 1
	if cond then
		print("  PASS " .. msg)
	else
		failures = failures + 1
		print("  FAIL " .. msg)
	end
end

local function suite(name)
	print(name)
end

-- ---------------------------------------------------------------------------
-- Setup
-- ---------------------------------------------------------------------------
vim.opt.rtp:prepend(".")
require("touchup").setup()

-- ---------------------------------------------------------------------------
-- config
-- ---------------------------------------------------------------------------
suite("config")
local config = require("touchup.config")
local cfg = config.merge({ bullets = { enabled = false } })
ok(cfg.bullets.enabled == false, "merge keeps user value")
ok(cfg.code_blocks.enabled == true, "code_blocks default enabled")
ok(cfg.checkboxes.enabled == true, "checkboxes default enabled")
ok(cfg.markers.enabled == true, "markers default enabled")
ok(cfg.quotes.enabled == true, "quotes default enabled")
ok(cfg.enter.enabled == true, "enter default enabled")
ok(cfg.links.enabled == true, "links default enabled")
ok(cfg.admonitions.enabled == true, "admonitions default enabled")
ok(cfg.comment_blocks.enabled == true, "comment_blocks default enabled")
ok(cfg.yap.enabled == true, "yap styling default enabled")
ok(vim.deep_equal(cfg.filetypes, { "markdown" }), "filetypes default")
ok(cfg.headings == nil, "headings config removed")

-- checkboxes.icons: per-key merge (override existing state, add a new one,
-- leave every untouched default state alone)
local defaults = require("touchup.config").defaults
local icon_cfg = config.merge({
	checkboxes = {
		icons = {
			["x"] = { text = "X", hl = "MyChecked" },
			["z"] = { text = "Z", hl = "MyCustom" },
		},
	},
})
ok(icon_cfg.checkboxes.icons.x.text == "X" and icon_cfg.checkboxes.icons.x.hl == "MyChecked", "checkboxes.icons overrides an existing state")
ok(icon_cfg.checkboxes.icons.z.text == "Z" and icon_cfg.checkboxes.icons.z.hl == "MyCustom", "checkboxes.icons adds a brand-new state")
ok(
	vim.deep_equal(icon_cfg.checkboxes.icons["X"], defaults.checkboxes.icons["X"]),
	"checkboxes.icons leaves untouched states (uppercase X) at their default"
)
ok(
	vim.deep_equal(icon_cfg.checkboxes.icons["/"], defaults.checkboxes.icons["/"]),
	"checkboxes.icons leaves untouched states (/) at their default"
)
ok(icon_cfg.checkboxes.icons[" "] == nil, "checkboxes.icons has no entry for unchecked state")

-- ---------------------------------------------------------------------------
-- markers delimiter extraction (pure pattern logic)
-- ---------------------------------------------------------------------------
suite("markers delimiter patterns")
local function lead_trail(node_type, text)
	local ds
	if node_type == "code_span" then
		ds = "`"
	elseif node_type == "strikethrough" then
		ds = "~"
	else
		ds = "*_"
	end
	return #(text:match("^[" .. ds .. "]+") or ""), #(text:match("[" .. ds .. "]+$") or "")
end
local l, t
l, t = lead_trail("code_span", "`code`")
ok(l == 1 and t == 1, "code_span: `code` -> lead=1 trail=1")
l, t = lead_trail("code_span", "`**`")
ok(l == 1 and t == 1, "code_span: `**` -> lead=1 trail=1 (not 3)")
l, t = lead_trail("code_span", "`` ``")
ok(l == 2 and t == 2, "code_span: `` `` -> lead=2 trail=2")
l, t = lead_trail("strong_emphasis", "**bold**")
ok(l == 2 and t == 2, "strong_emphasis: **bold** -> lead=2 trail=2")
l, t = lead_trail("emphasis", "*italic*")
ok(l == 1 and t == 1, "emphasis: *italic* -> lead=1 trail=1")
l, t = lead_trail("strikethrough", "~~strike~~")
ok(l == 2 and t == 2, "strikethrough: ~~strike~~ -> lead=2 trail=2")
l, t = lead_trail("strong_emphasis", "__bold__")
ok(l == 2 and t == 2, "strong_emphasis: __bold__ -> lead=2 trail=2")
l, t = lead_trail("emphasis", "_italic_")
ok(l == 1 and t == 1, "emphasis: _italic_ -> lead=1 trail=1")

-- ---------------------------------------------------------------------------
-- links (split_formatting and build_label_segments)
-- ---------------------------------------------------------------------------
suite("links")
local links = require("touchup.links")

local function seg(name, want, got)
	ok(vim.deep_equal(got, want), name .. " | got=" .. vim.inspect(got))
end

-- split_formatting
seg(
	"strong_emphasis: **bold**",
	{ { "**", "TouchupDim" }, { "bold", "TouchupLinkLabelBold" }, { "**", "TouchupDim" } },
	links.split_formatting("strong_emphasis", "**bold**")
)
seg(
	"emphasis: *italic*",
	{ { "*", "TouchupDim" }, { "italic", "TouchupLinkLabelItalic" }, { "*", "TouchupDim" } },
	links.split_formatting("emphasis", "*italic*")
)
seg(
	"strikethrough: ~~strike~~",
	{ { "~~", "TouchupDim" }, { "strike", "TouchupLinkLabelStrikethrough" }, { "~~", "TouchupDim" } },
	links.split_formatting("strikethrough", "~~strike~~")
)
seg(
	"code_span: `code`",
	{ { "`", "TouchupDim" }, { "code", "TouchupLinkLabelCode" }, { "`", "TouchupDim" } },
	links.split_formatting("code_span", "`code`")
)
seg(
	"strong_emphasis: __bold__ (underscore)",
	{ { "__", "TouchupDim" }, { "bold", "TouchupLinkLabelBold" }, { "__", "TouchupDim" } },
	links.split_formatting("strong_emphasis", "__bold__")
)
seg(
	"code_span: triple backtick",
	{ { "```", "TouchupDim" }, { "code", "TouchupLinkLabelCode" }, { "```", "TouchupDim" } },
	links.split_formatting("code_span", "```code```")
)

-- build_label_segments
seg("plain text", { { "hello world", "TouchupLinkLabel" } }, links.build_label_segments("hello world", 0, {}))

seg(
	"bold mid-text",
	{
		{ "a ", "TouchupLinkLabel" },
		{ "**", "TouchupDim" },
		{ "bold", "TouchupLinkLabelBold" },
		{ "**", "TouchupDim" },
		{ " word", "TouchupLinkLabel" },
	},
	links.build_label_segments("a **bold** word", 0, {
		{ sc = 2, ec = 10, type = "strong_emphasis", text = "**bold**" },
	})
)

seg(
	"bold at start",
	{
		{ "**", "TouchupDim" },
		{ "start", "TouchupLinkLabelBold" },
		{ "**", "TouchupDim" },
		{ " text", "TouchupLinkLabel" },
	},
	links.build_label_segments("**start** text", 0, {
		{ sc = 0, ec = 9, type = "strong_emphasis", text = "**start**" },
	})
)

seg(
	"bold at end",
	{
		{ "text ", "TouchupLinkLabel" },
		{ "**", "TouchupDim" },
		{ "end", "TouchupLinkLabelBold" },
		{ "**", "TouchupDim" },
	},
	links.build_label_segments("text **end**", 0, {
		{ sc = 5, ec = 12, type = "strong_emphasis", text = "**end**" },
	})
)

seg("non-zero start_col", { { "link", "TouchupLinkLabel" } }, links.build_label_segments("link", 10, {}))

seg(
	"two formatting nodes",
	{
		{ "**", "TouchupDim" },
		{ "a", "TouchupLinkLabelBold" },
		{ "**", "TouchupDim" },
		{ " and ", "TouchupLinkLabel" },
		{ "*", "TouchupDim" },
		{ "b", "TouchupLinkLabelItalic" },
		{ "*", "TouchupDim" },
	},
	links.build_label_segments("**a** and *b*", 0, {
		{ sc = 0, ec = 5, type = "strong_emphasis", text = "**a**" },
		{ sc = 10, ec = 13, type = "emphasis", text = "*b*" },
	})
)

-- build_autolink_segments
seg(
	"autolink http",
	{ { "<", "TouchupDim" }, { "http://link.com", "TouchupLinkLabel" }, { ">", "TouchupDim" } },
	links.build_autolink_segments("<http://link.com>")
)
seg(
	"autolink email",
	{ { "<", "TouchupDim" }, { "user@example.com", "TouchupLinkLabel" }, { ">", "TouchupDim" } },
	links.build_autolink_segments("<user@example.com>")
)

-- ---------------------------------------------------------------------------
-- commentblocks (type extraction and tool region scan)
-- ---------------------------------------------------------------------------
suite("commentblocks")
local commentblocks = require("touchup.commentblocks")

local function type_is(want, line)
	local got = commentblocks.type_of(line)
	ok(got == want, ("type_of %q -> %s"):format(line, tostring(got)))
end
type_is("thinking", "<!-- pitel:thinking")
type_is("error", "<!-- pitel:error")
type_is("tool", '<!-- pitel:tool {"id":"call_1"} -->')
type_is("tool", "<!-- yap:tool {} -->")
type_is("error", "<!-- yap:error")
type_is("usage", "<!-- pitel:usage {} -->")
type_is("note", "<!-- note")
type_is("todo", "  <!-- todo: indent ok")
type_is(nil, "<!-- /pitel:tool -->")
type_is(nil, "plain text")
type_is(nil, "--> stray closer")

-- label span covers `pitel:thinking`, not the `<!--` prefix
local t, s, e = commentblocks.type_of("<!-- pitel:thinking")
ok(t == "thinking" and s == 6 and e == 19, "type_of returns pitel: label span")
local t2, s2, e2 = commentblocks.type_of("<!-- note")
ok(t2 == "note" and s2 == 6 and e2 == 9, "type_of returns generic label span")

local region = {
	"<!-- pitel:tool {\"id\":\"c1\",\"name\":\"edit\"} -->", -- 1
	"Successfully replaced 1 block(s) in main.go.",
	"<!-- pitel:ui",
	"```diff",
	"# not a heading, diff context",
	"-->",
	"<!-- /pitel:tool -->", -- 7
	"after",
}
ok(commentblocks.find_tool_end(region, 1) == 7, "find_tool_end finds closer")
ok(commentblocks.find_tool_end({ "<!-- pitel:tool {} -->", "# @user", "<!-- /pitel:tool -->" }, 1) == nil, "find_tool_end stops at heading")
ok(commentblocks.find_tool_end({ "<!-- pitel:tool {} -->", "```", "# @user", "```", "<!-- /pitel:tool -->" }, 1) == 5, "find_tool_end ignores heading inside fence")
ok(commentblocks.find_tool_end({ "<!-- pitel:tool {} -->", "result" }, 1) == nil, "find_tool_end unclosed -> nil")

-- spans: one forward pass over the lines, fence- and comment-aware. Shape is
-- "<srow>-<erow>:<ctype>" per span, erow being the 1-based last covered line.
local function shapes(lines)
	local out = {}
	for _, s in ipairs(commentblocks.spans(lines)) do
		out[#out + 1] = ("%d-%d:%s"):format(s[1], s[2], tostring(s[3]))
	end
	return table.concat(out, " ")
end

ok(shapes({}) == "", "no lines -> no spans")
ok(shapes({ "<!-- yap:tool {} -->", "ok", "<!-- /yap:tool -->" }) == "0-3:tool", "yap tool spans result")
ok(shapes({ "<!-- yap:tool", "{}", "-->", "error: missing", "<!-- /yap:tool -->" }) == "0-5:tool", "multi-line yap tool")
ok(shapes({ "plain text" }) == "", "no comments -> no spans")
ok(
	shapes({ "<!-- pitel:tool {}", "result", "<!-- /pitel:tool -->" }) == "0-3:tool",
	"tool region is one span, header through closer"
)
ok(
	shapes({
		"<!-- pitel:tool",
		"{",
		'  "name": "write"',
		"}",
		"-->",
		"ok",
		"<!-- /pitel:tool -->",
	}) == "0-7:tool",
	"multi-line header: one span"
)
ok(
	shapes({ "<!-- pitel:thinking", "hmm", "-->" }) == "0-3:thinking",
	"thinking spans to its --> closer"
)
ok(shapes({ "<!-- pitel:usage {} -->" }) == "0-1:usage", "single-line comment is one line")
ok(
	shapes({ "<!-- pitel:tool {}", "<!-- pitel:ui", "```diff", "a", "-->", "<!-- /pitel:tool -->" })
		== "0-6:tool",
	"legacy ui comment is part of the region, not a span of its own"
)
ok(
	shapes({ "```", "<!-- pitel:tool {fake}", "# @user", "```", "<!-- pitel:tool {}", "<!-- /pitel:tool -->" })
		== "4-6:tool",
	"a marker inside a fence is literal content"
)
ok(
	shapes({ "<!-- /pitel:tool -->" }) == "0-1:nil",
	"a closer is a block, just without a label"
)
ok(shapes({ "<!-- note", "body", "-->", "text" }) == "0-3:note", "generic comment block")
ok(shapes({ "text", "<!-- hi -->", "text" }) == "1-2:hi", "single-line comment gets its label")
ok(shapes({ "text", "<!-- -->", "text" }) == "1-2:nil", "wordless comment is a block without a label")
ok(
	shapes({ "# @user", "", "<!-- pitel:tool {}", "unclosed" }) == "2-4:tool",
	"an unclosed region runs to the end of the buffer"
)

-- clear() drops a buffer's cached spans and pending rebuild (BufDelete)
commentblocks.clear(0)
ok(true, "clear(0) does not throw")

-- Rendering after an edit must use current spans immediately. Regression for
-- the old idle cache, which deliberately served stale regions for 1.5 seconds.
do
	local api = vim.api
	local orig_set = api.nvim_buf_set_extmark
	local marks = {}
	api.nvim_buf_set_extmark = function(_, _, row, _, opts)
		marks[#marks + 1] = { row = row, end_row = opts.end_row }
		return 0
	end

	local buf = api.nvim_create_buf(false, true)
	api.nvim_buf_set_lines(buf, 0, -1, false, { "plain" })
	commentblocks.render("ns", buf, 0, 1)
	ok(#marks == 0, "initial plain text has no comment marks")

	api.nvim_buf_set_lines(buf, 0, -1, false, { "<!-- pitel:thinking", "now", "-->" })
	commentblocks.render("ns", buf, 0, 3)
	local ranges = vim.tbl_filter(function(m)
		return m.end_row ~= nil
	end, marks)
	ok(#ranges == 1 and ranges[1].row == 0 and ranges[1].end_row == 3, "edited comment renders immediately")

	api.nvim_buf_set_lines(buf, 0, -1, false, { "plain again" })
	marks = {}
	commentblocks.render("ns", buf, 0, 1)
	ok(#marks == 0, "removed comment stops rendering immediately")

	commentblocks.clear(buf)
	api.nvim_buf_set_extmark = orig_set
end

-- The label mark must use coordinates from the live opener, not cached columns.
-- (The diagnostic accessor exposes the cache so this stale-coordinate case is deterministic.)
do
	local api = vim.api
	local orig_set = api.nvim_buf_set_extmark
	local marks = {}
	api.nvim_buf_set_extmark = function(_, _, row, col, opts)
		if opts.end_col then
			marks[#marks + 1] = { row = row, col = col, end_col = opts.end_col }
		end
		return 0
	end
	local b = api.nvim_create_buf(false, true)
	api.nvim_buf_set_lines(b, 0, -1, false, { "<!-- longlabel blah" })
	local spans = commentblocks._spans(b)
	spans[1][4], spans[1][5] = 1000, 1001 -- simulate stale cached coordinates
	commentblocks.render("ns", b, 0, 1)
	ok(#marks == 1 and marks[1].col == 5 and marks[1].end_col == 14, "comment label coordinates come from the live opener line")
	api.nvim_buf_set_extmark = orig_set
	commentblocks.clear(b)
end

-- Cached spans before and after the viewport must not be visited, while
-- a region opened above the viewport must still paint the visible rows.
do
	local api = vim.api
	local orig_set = api.nvim_buf_set_extmark
	local marks = {}
	api.nvim_buf_set_extmark = function(_, _, row, _, opts)
		marks[#marks + 1] = { row, opts.end_row }
		return 0
	end
	local b = api.nvim_create_buf(false, true)
	local lines = {}
	for i = 1, 200 do
		lines[#lines + 1] = "<!-- note -->"
	end
	lines[#lines + 1] = "<!-- pitel:tool {} -->"
	for i = 1, 20 do
		lines[#lines + 1] = "result"
	end
	lines[#lines + 1] = "<!-- /pitel:tool -->"
	for i = 1, 200 do
		lines[#lines + 1] = "<!-- note -->"
	end
	api.nvim_buf_set_lines(b, 0, -1, false, lines)
	commentblocks.render("ns", b, 205, 210)
	local ranges = vim.tbl_filter(function(m)
		return m[2] ~= nil
	end, marks)
	ok(#ranges == 1 and ranges[1][1] == 205 and ranges[1][2] == 210, "cached tool region straddling viewport")
	marks = {}
	commentblocks.render("ns", b, 225, 226)
	ranges = vim.tbl_filter(function(m)
		return m[2] ~= nil
	end, marks)
	ok(#ranges == 1 and ranges[1][1] == 225, "cached comment after long region")
	api.nvim_buf_set_extmark = orig_set
	commentblocks.clear(b)
end

-- Append-aware span cache: streaming appends must produce exactly the same
-- spans as a fresh full rescan, and a non-append edit must still be correct.
do
	local api = vim.api
	local b = api.nvim_create_buf(false, true)
	local function full()
		return commentblocks.spans(api.nvim_buf_get_lines(b, 0, -1, false))
	end
	local function cached()
		return commentblocks._spans(b)
	end

	api.nvim_buf_set_lines(b, 0, -1, false, {
		"<!-- yap:tool {} -->", "result", "<!-- /yap:tool -->",
	})
	cached() -- establish the cache (full scan)

	-- Pure appends (streaming): open a tool region, grow it, close it, add prose.
	api.nvim_buf_set_lines(b, -1, -1, false, { "<!-- yap:tool {} -->", "out" })
	ok(vim.deep_equal(cached(), full()), "append: open tool region matches full scan")
	api.nvim_buf_set_lines(b, -1, -1, false, { "more out", "```", "fenced", "```" })
	ok(vim.deep_equal(cached(), full()), "append: growing tool region matches full scan")
	api.nvim_buf_set_lines(b, -1, -1, false, { "<!-- /yap:tool -->" })
	ok(vim.deep_equal(cached(), full()), "append: closing tool region matches full scan")
	api.nvim_buf_set_lines(b, -1, -1, false, { "<!-- yap:thinking", "hmm", "-->" })
	ok(vim.deep_equal(cached(), full()), "append: thinking block matches full scan")
	api.nvim_buf_set_lines(b, -1, -1, false, { "plain text" })
	ok(vim.deep_equal(cached(), full()), "append: trailing prose matches full scan")

	-- A non-append edit (in-place) must fall back to a full scan.
	api.nvim_buf_set_lines(b, 0, -1, false, { "<!-- pitel:tool {}", "x", "<!-- /pitel:tool -->" })
	ok(vim.deep_equal(cached(), full()), "non-append edit matches full scan")

	commentblocks.clear(b)
end

-- A reload (`:e!`, autoread/checktime) replaces the buffer text without any
-- on_lines event and detaches the listener, so the cache must be invalidated
-- through on_reload/on_detach. Serving the old spans made render throw
-- "Invalid 'col': out of range" on the shorter reloaded lines.
do
	local api = vim.api
	local path = vim.fn.tempname() .. ".md"
	local function write(lines)
		local fd = assert(io.open(path, "w"))
		fd:write(table.concat(lines, "\n") .. "\n")
		fd:close()
	end

	write({ "# @assistant", "<!-- note -->", "text" })
	local orig_autoread = vim.o.autoread
	vim.o.autoread = true
	vim.cmd.edit(path)
	local rb = api.nvim_get_current_buf()
	local function full()
		return commentblocks.spans(api.nvim_buf_get_lines(rb, 0, -1, false))
	end
	commentblocks._spans(rb) -- establish the cache (full scan)

	write({ "# @assistant", "x", "y" }) -- same line count, shorter lines
	vim.cmd("checktime")
	ok(vim.deep_equal(commentblocks._spans(rb), full()), "reload: cached spans match a full scan")
	ok(pcall(commentblocks.render, api.nvim_create_namespace("t"), rb, 0, 3), "reload: render does not raise")

	-- The listener survives the reload: a later append must stay consistent.
	api.nvim_buf_set_lines(rb, -1, -1, false, { "<!-- yap:thinking", "hmm", "-->" })
	ok(vim.deep_equal(commentblocks._spans(rb), full()), "reload: append after reload matches full scan")

	vim.o.autoread = orig_autoread
	commentblocks.clear(rb)
	os.remove(path)
	vim.cmd("silent! bwipeout!")
	api.nvim_set_current_buf(api.nvim_create_buf(false, true))
end

-- ---------------------------------------------------------------------------
-- yap styling: exact headings and tool-scoped statuses
suite("yap styling")
local api = vim.api
local yap = require("touchup.yap")
ok(yap.role("# @user") == "user" and yap.role("# @assistant") == "assistant", "exact role headings")
ok(yap.role("## @user") == nil and yap.role("# @user extra") == nil, "not prose or subheadings")
do
	local orig = api.nvim_buf_set_extmark
	local marks = {}
	api.nvim_buf_set_extmark = function(_, _, row, _, opts)
		marks[#marks + 1] = { row, opts.hl_group }
		return 0
	end
	local buf = api.nvim_create_buf(false, true)
	api.nvim_buf_set_lines(buf, 0, -1, false, { "# @user", "```", "# @user", "```", "# @assistant", "# ordinary" })
	local root = vim.treesitter.get_parser(buf, "markdown"):parse()[1]:root()
	yap.render("ns", buf, 0, 6, root)
	ok(vim.deep_equal(marks, { { 0, "TouchupYapUser" }, { 4, "TouchupYapAssistant" } }), "actual role headings, not fenced output")
	api.nvim_buf_set_extmark = orig
end
ok(commentblocks.status_line("Successfully wrote 3 bytes", true, false) == "TouchupToolSuccess", "confirmation")
ok(commentblocks.status_line("error: missing tool", true, false) == "TouchupToolError", "tool error")
ok(commentblocks.status_line("[exit code 2]", false, true) == "TouchupToolError", "failed exit")
ok(commentblocks.status_line("[exit code 0]", false, true) == "TouchupToolSuccess", "successful exit")
ok(commentblocks.status_line("[curl exit code 7]", false, true) == "TouchupToolError", "curl failure")
ok(commentblocks.status_line("[exit code 2]", false, false) == nil, "nontrailing exit text not a status")
do
	local orig = api.nvim_buf_set_extmark
	local marks = {}
	api.nvim_buf_set_extmark = function(_, _, row, _, opts)
		if opts.hl_group == "TouchupToolSuccess" or opts.hl_group == "TouchupToolError" then
			marks[#marks + 1] = { row, opts.hl_group }
		end
		return 0
	end
	local buf = api.nvim_create_buf(false, true)
	api.nvim_buf_set_lines(buf, 0, -1, false, {
		"Successfully outside", "<!-- yap:tool {} -->", "Successfully replaced 1 block(s).",
		"<!-- /yap:tool -->", "<!-- yap:tool", "{}", "-->", "error: missing tool",
		"<!-- /yap:tool -->", "<!-- yap:tool {} -->", "output", "[exit code 3]",
		"<!-- /yap:tool -->", "<!-- pitel:tool {} -->", "error: legacy", "<!-- /pitel:tool -->",
	})
	commentblocks.render("ns", buf, 0, 16, false, true)
	ok(vim.deep_equal(marks, { { 2, "TouchupToolSuccess" }, { 7, "TouchupToolError" }, { 11, "TouchupToolError" } }), "only yap tool status lines styled")
	marks = {}
	commentblocks.render("ns", buf, 7, 8, false, true)
	ok(vim.deep_equal(marks, { { 7, "TouchupToolError" } }), "status with opener off screen")
	api.nvim_buf_set_extmark = orig
	commentblocks.clear(buf)
end

-- ---------------------------------------------------------------------------
-- enter (smart_enter callback)
-- ---------------------------------------------------------------------------
suite("enter")
local api = vim.api

-- Get the <Plug> mapping callback by creating a markdown buffer
local enter_buf = api.nvim_create_buf(false, true)
api.nvim_set_current_buf(enter_buf)
vim.bo[enter_buf].filetype = "markdown"
local enter_cb = assert(
	vim.fn.maparg("<Plug>(touchup-smart-enter)", "i", false, true).callback,
	"<Plug> callback not found"
)

local orig_cursor = api.nvim_win_get_cursor
local orig_feedkeys = api.nvim_feedkeys

---@param lines string[]
---@param cursor integer[]  {row, col} 1-based, 0-based
---@return boolean fed_cr, string[] lines
local function invoke(lines, cursor)
	local b = api.nvim_create_buf(false, true)
	api.nvim_set_current_buf(b)
	vim.bo[b].filetype = "markdown"
	api.nvim_exec_autocmds("FileType", { pattern = "markdown" })
	api.nvim_buf_set_lines(b, 0, -1, false, lines)
	api.nvim_win_get_cursor = function()
		return cursor
	end

	-- Track whether feedkeys was called with <CR> (fallthrough)
	local fed_cr = false
	api.nvim_feedkeys = function(keys, mode, _)
		if keys:match("\r") or keys:match("\n") then
			fed_cr = true
		end
	end

	pcall(enter_cb)
	api.nvim_win_get_cursor = orig_cursor
	api.nvim_feedkeys = orig_feedkeys

	return fed_cr, api.nvim_buf_get_lines(b, 0, -1, false)
end

local function case(name, want_fed_cr, want_lines, lines, cursor)
	local fed_cr, got = invoke(lines, cursor)
	ok(
		vim.deep_equal(got, want_lines) and fed_cr == want_fed_cr,
		name
			.. (not vim.deep_equal(got, want_lines) and (" | lines=" .. vim.inspect(got)) or "")
			.. (fed_cr ~= want_fed_cr and (" | fed_cr=" .. tostring(fed_cr)) or "")
	)
end

case("plain item continues", false, { "- one", "- " }, { "- one" }, { 1, 5 })
case("checked -> unchecked", false, { "- [x] done", "- [ ] " }, { "- [x] done" }, { 1, 10 })
case("custom state -> [ ]", false, { "- [!] imp", "- [ ] " }, { "- [!] imp" }, { 1, 9 })
case("empty item exits", false, { "" }, { "- " }, { 1, 2 })
case("empty checkbox exits", false, { "" }, { "- [ ] " }, { 1, 6 })
case("non-list passthrough", true, { "hello" }, { "hello" }, { 1, 5 })
case("cursor in prefix", true, { "- one" }, { "- one" }, { 1, 1 })
case("mid-item split", false, { "- o", "- ne" }, { "- one" }, { 1, 3 })
case("nested keeps indent", false, { "  - a", "  - " }, { "  - a" }, { 1, 6 })
case("**bold NOT a list", true, { "**something**" }, { "**something**" }, { 1, 14 })
case("bold inside list", false, { "- **bold**", "- " }, { "- **bold**" }, { 1, 10 })
case("** mid not continued", true, { "**something**" }, { "**something**" }, { 1, 3 })
case("* bullet continues", false, { "* one", "* " }, { "* one" }, { 1, 7 })
case("* checked -> unchecked", false, { "* [x] done", "* [ ] " }, { "* [x] done" }, { 1, 12 })
case("* empty exits", false, { "" }, { "* " }, { 1, 2 })
case("* mid split", false, { "* o", "* ne" }, { "* one" }, { 1, 3 })
case("+ bullet continues", false, { "+ one", "+ " }, { "+ one" }, { 1, 7 })
case("+ checked -> unchecked", false, { "+ [x] done", "+ [ ] " }, { "+ [x] done" }, { 1, 12 })
case("numbered dot continues", false, { "1. one", "2. " }, { "1. one" }, { 1, 6 })
case("numbered paren continues", false, { "1) one", "2) " }, { "1) one" }, { 1, 6 })
case("numbered empty exits", false, { "" }, { "1. " }, { 1, 3 })
case("numbered nested", false, { "  5. a", "  6. " }, { "  5. a" }, { 1, 6 })
case("numbered mid split", false, { "1. o", "2. ne" }, { "1. one" }, { 1, 4 })
case("numbered checkbox", false, { "1. [x] done", "2. [ ] " }, { "1. [x] done" }, { 1, 11 })
case("multi-digit: 10. -> 11.", false, { "10. item", "11. " }, { "10. item" }, { 1, 10 })
case("multi-digit: 99. -> 100.", false, { "99. item", "100. " }, { "99. item" }, { 1, 10 })
-- Cursor inside checkbox marker: treated as prefix, falls through
case("cursor inside checkbox [", true, { "- [x] text" }, { "- [x] text" }, { 1, 3 })
case("cursor inside checkbox x", true, { "- [x] text" }, { "- [x] text" }, { 1, 4 })
case("cursor inside checkbox ]", true, { "- [x] text" }, { "- [x] text" }, { 1, 5 })
case("numbered cursor in prefix", true, { "1. one" }, { "1. one" }, { 1, 2 })
case("numbered not a list", true, { "99 bottles" }, { "99 bottles" }, { 1, 10 })
-- Multi-line: continuation on line 1 shouldn't lose line 2
case("multi-line: line 2 preserved", false, { "- a", "- ", "- b" }, { "- a", "- b" }, { 1, 3 })

-- ---------------------------------------------------------------------------
-- indent/dedent: renumber numbered list items
-- ---------------------------------------------------------------------------
suite("indent/dedent")
local shift_fn = require("touchup.enter")._renumber_after_shift

---@param name string
---@param want string   expected line after shift
---@param input string  line under cursor
---@param above string[] lines above the cursor
local function check_shift(name, want, input, above)
	local b = api.nvim_create_buf(false, true)
	api.nvim_set_current_buf(b)
	local all = vim.list_extend(vim.deepcopy(above), { input })
	api.nvim_buf_set_lines(b, 0, -1, false, all)
	api.nvim_win_set_cursor(0, { #all, 0 })
	api.nvim_set_current_buf(b)
	shift_fn()
	local got = api.nvim_buf_get_lines(b, #all - 1, #all, false)[1]
	ok(got == want, name .. " | want=" .. vim.inspect(want) .. " got=" .. vim.inspect(got))
end

-- indent: scan for sibling, else reset to 1
check_shift("indent: sibling 4. follows 3.", "   4. item", "   5. item", { "1. a", "   3. b" })
check_shift("indent: no sibling resets to 1", "   1. item", "   5. item", { "1. a" })
check_shift("indent: checkbox 5. [x] -> 1. [x]", "   1. [x] task", "   5. [x] task", { "1. a" })
check_shift("indent: * bullet unchanged", "   * item", "   * item", { "1. a" })
check_shift("indent: multi-digit 10. -> 1.", "   1. item", "   10. item", { "1. a" })

-- dedent: scan for sibling, else reset to 1
check_shift("dedent: sibling 2. follows 1.", "2. item", "1. item", { "1. first" })
check_shift("dedent: sibling 3. follows 2.", "3. item", "99. item", { "1. a", "2. b" })
check_shift("dedent: no sibling resets to 1", "1. item", "5. item", { "some text" })
check_shift("dedent: skips blank line to find sibling", "3. item", "5. item", { "1. a", "2. b", "" })
check_shift("dedent: skips deeper child, finds parent as sibling", "2. item", "5. item", { "1. parent", "  2. child" })
check_shift("dedent: checkbox follows sibling", "3. [x] task", "99. [x] task", { "1. a", "2. b" })
check_shift("dedent: + bullet unchanged", "+ item", "+ item", { "1. a" })
check_shift("dedent: bullet ignored, resets to 1", "1. item", "5. item", { "- bullet" })
check_shift("dedent: non-list resets to 1", "1. item", "5. item", { "plain text" })

-- ---------------------------------------------------------------------------
-- highlight groups: block backgrounds copy CursorLine
-- ---------------------------------------------------------------------------
suite("highlight groups")
local hl_bg = function(name)
	return api.nvim_get_hl(0, { name = name, link = false }).bg
end
-- A window's highlight namespace can remap a group for that window only
-- (neogit remaps CursorLine), so the backgrounds must not delegate to another
-- group's definition: they own the attributes and resolve to them everywhere.
api.nvim_set_hl(0, "CursorLine", { bg = 0x223344 })
require("touchup").setup()
ok(hl_bg("TouchupCommentBlock") == 0x223344, "comment block background copies CursorLine")
ok(hl_bg("TouchupCodeBlock") == 0x223344, "code block background copies CursorLine")
ok(hl_bg("TouchupQuote") == 0x223344, "quote background copies CursorLine")
ok(
	api.nvim_get_hl(0, { name = "TouchupCommentBlock", link = true }).link == nil,
	"background group is not a link"
)

-- The copy has to follow the theme, both when a scheme clears the groups (every
-- `:colorscheme` starts with `:hi clear`) and when it only re-colors CursorLine.
api.nvim_set_hl(0, "CursorLine", { bg = 0x445566 })
vim.cmd("doautocmd ColorScheme")
ok(hl_bg("TouchupCommentBlock") == 0x445566, "background follows CursorLine on ColorScheme")
ok(hl_bg("TouchupCodeBlock") == 0x445566, "code block background follows ColorScheme")

-- A group the user defined is theirs to keep.
api.nvim_set_hl(0, "TouchupCommentBlock", { bg = 0xabcdef })
api.nvim_set_hl(0, "CursorLine", { bg = 0x111111 })
vim.cmd("doautocmd ColorScheme")
ok(hl_bg("TouchupCommentBlock") == 0xabcdef, "user-defined background group survives ColorScheme")
ok(hl_bg("TouchupCodeBlock") == 0x111111, "untouched background group still follows CursorLine")

-- The pre-copy definition (a link to CursorLine) is recognized as touchup's and
-- converted, so an upgrade in a running session does not leave a link behind.
api.nvim_set_hl(0, "TouchupQuote", { link = "CursorLine", default = true })
require("touchup.hl").setup()
ok(hl_bg("TouchupQuote") == 0x111111, "a legacy link definition is converted to a copy")
ok(hl_bg("TouchupCommentBlock") == 0xabcdef, "conversion leaves the user's group alone")

-- ---------------------------------------------------------------------------
-- block backgrounds: the fold line is painted by its own mark
-- ---------------------------------------------------------------------------
suite("block backgrounds")
do
	local b = api.nvim_create_buf(false, true)
	api.nvim_buf_set_lines(b, 0, -1, false, {
		"<!-- yap:tool -->",
		"result line",
		"<!-- /yap:tool -->",
		"plain text",
	})
	api.nvim_set_current_buf(b)
	local win = api.nvim_get_current_win()
	vim.wo[win].foldmethod = "manual"
	vim.wo[win].foldenable = true

	local function render_marks()
		local orig = api.nvim_buf_set_extmark
		local marks = {}
		api.nvim_buf_set_extmark = function(_, _, row, _, opts)
			marks[#marks + 1] = { row = row, opts = opts }
			return 0
		end
		commentblocks.render("ns", b, 0, 4)
		api.nvim_buf_set_extmark = orig
		return marks
	end

	-- A closed fold is drawn as one line highlighted with Folded, which ignores
	-- the mark covering the hidden rows, so the block's first line carries a
	-- line highlight of its own.
	vim.cmd("1,3fold")
	ok(vim.fn.foldclosed(1) == 1, "fixture: the block is folded shut")
	local marks = render_marks()
	ok(marks[1] and marks[1].opts.hl_group == "TouchupCommentBlock", "folded block keeps its background mark")
	ok(marks[2] and marks[2].row == 0 and marks[2].opts.line_hl_group == "TouchupCommentBlock", "the fold line gets its own line highlight")

	-- The line highlight must be a mark of its own. On a mark with `end_row`,
	-- Vim applies line_hl_group at the end position as well, i.e. to the line
	-- after the range: that painted the blank separator between two blocks and
	-- made consecutive blocks look like one continuous background.
	local bleed = {}
	for _, m in ipairs(render_marks()) do
		if m.opts.end_row ~= nil and m.opts.line_hl_group ~= nil then
			bleed[#bleed + 1] = m.row
		end
	end
	ok(#bleed == 0, "no range mark carries line_hl_group (it would paint the next line)")

	-- Same when the fold is open: the line highlight is harmless, and the paint
	-- comes from the range mark as before.
	vim.cmd("1foldopen")
	marks = render_marks()
	ok(
		marks[2] and marks[2].opts.line_hl_group == "TouchupCommentBlock",
		"an open block still gets the same line highlight"
	)
	commentblocks.clear(b)
end

-- ---------------------------------------------------------------------------
-- disable / re-enable
-- ---------------------------------------------------------------------------
suite("disable")
local touchup = require("touchup")
local b = enter_buf
api.nvim_set_current_buf(b)
ok(vim.fn.exists(":TouchupDisable") == 2, "disable command exists")
ok(vim.fn.maparg("<CR>", "i", false, true).rhs == "<Plug>(touchup-smart-enter)", "smart Enter installed")
local orig_provider = api.nvim_set_decoration_provider
local disabled = false
api.nvim_set_decoration_provider = function(ns, opts)
	if vim.tbl_isempty(opts) then disabled = true end
	return orig_provider(ns, opts)
end
vim.cmd.TouchupDisable()
api.nvim_set_decoration_provider = orig_provider
ok(disabled, "decoration provider disabled")
ok(vim.fn.maparg("<CR>", "i", false, true).rhs == nil, "Enter mapping removed")
ok(vim.fn.maparg("<C-t>", "i", false, true).rhs == nil, "indent mapping removed")
ok(vim.fn.maparg("<C-d>", "i", false, true).rhs == nil, "dedent mapping removed")
ok(#api.nvim_get_autocmds({ group = "Touchup" }) == 0, "autocmds removed")
local later = api.nvim_create_buf(false, true)
api.nvim_set_current_buf(later)
vim.bo[later].filetype = "markdown"
ok(vim.fn.maparg("<CR>", "i", false, true).rhs == nil, "new markdown buffer stays disabled")
touchup.setup()
api.nvim_set_current_buf(b)
ok(vim.fn.maparg("<CR>", "i", false, true).rhs == "<Plug>(touchup-smart-enter)", "setup re-enables existing buffer")
api.nvim_set_current_buf(later)
ok(vim.fn.maparg("<CR>", "i", false, true).rhs == "<Plug>(touchup-smart-enter)", "setup re-enables new buffer")
vim.keymap.set("i", "<CR>", "user-map", { buffer = later })
vim.cmd.TouchupDisable()
ok(vim.fn.maparg("<CR>", "i", false, true).rhs == "user-map", "disable preserves user-replaced mapping")

-- ---------------------------------------------------------------------------
print(string.format("\n%d/%d passed, %d failed", checks - failures, checks, failures))
if failures > 0 then
	os.exit(1)
end

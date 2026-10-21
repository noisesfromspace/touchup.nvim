local M = {}

local api = vim.api

-- The block backgrounds follow CursorLine but copy its attributes instead of
-- linking to it. A link is resolved in the *window's* highlight namespace, and
-- a plugin can put a namespace on a window that remaps a group or two there for
-- that window only (neogit remaps CursorLine). Linking would then resolve to a
-- CursorLine without a background, silently blanking every block background in
-- that window while every other touchup decoration keeps drawing.
local CURSORLINE_GROUPS = { "TouchupCodeBlock", "TouchupQuote", "TouchupCommentBlock" }

-- Attributes touchup last wrote for a background group, so it can tell its own
-- definition from one the user (or a colorscheme) made.
local copied = {}

---The group's attributes with links resolved, or nil when it is undefined.
local function resolve(name)
	local ok, hl = pcall(api.nvim_get_hl, 0, { name = name, link = false })
	if not ok or type(hl) ~= "table" or vim.tbl_isempty(hl) then
		return nil
	end
	return hl
end

---Whether a background group is touchup's to redefine: undefined, still a link
---to CursorLine (how it was defined before touchup copied the attributes), or
---exactly what touchup last wrote. Anything else was defined by the user or a
---colorscheme and is left alone.
local function ours(name)
	local ok, live = pcall(api.nvim_get_hl, 0, { name = name, link = true })
	if not ok or type(live) ~= "table" or vim.tbl_isempty(live) then
		return true
	end
	if live.link == "CursorLine" then
		return true
	end
	local res = resolve(name)
	return copied[name] ~= nil and res ~= nil and vim.deep_equal(res, copied[name])
end

---(Re)define the block backgrounds from CursorLine's current attributes.
---Called by setup() and again on ColorScheme: `:colorscheme` starts with
---`:hi clear` (which removes the groups), and a scheme that only re-colors
---CursorLine would otherwise leave a copy of the previous theme behind.
function M.copy_cursorline()
	local source = resolve("CursorLine") or {}
	local attrs = { bg = source.bg, ctermbg = source.ctermbg }
	if not (attrs.bg or attrs.ctermbg) then
		-- Nothing to copy (a transparent or attribute-less CursorLine): link, so
		-- the group at least tracks the theme.
		attrs = { link = "CursorLine", default = true }
	end

	for _, name in ipairs(CURSORLINE_GROUPS) do
		if ours(name) then
			-- Drop the old definition first: `default = true` refuses to update a
			-- group that is already defined.
			api.nvim_set_hl(0, name, {})
			api.nvim_set_hl(0, name, attrs)
			copied[name] = resolve(name)
		end
	end
end

---Define all highlight groups (default = true so colorschemes can override)
function M.setup()
	local set = api.nvim_set_hl
	set(0, "TouchupBulletDash", { link = "NonText", default = true })
	set(0, "TouchupBulletPlus", { link = "NonText", default = true })
	set(0, "TouchupBulletStar", { link = "NonText", default = true })
	M.copy_cursorline()
	set(0, "TouchupCommentBlockLabel", { link = "Special", default = true })
	set(0, "TouchupCommentBlockThinking", { link = "DiagnosticHint", default = true })
	set(0, "TouchupCommentBlockError", { link = "DiagnosticError", default = true })
	set(0, "TouchupCommentBlockTool", { link = "DiagnosticInfo", default = true })
	set(0, "TouchupCommentBlockUi", { link = "DiagnosticOk", default = true })
	set(0, "TouchupCommentBlockUsage", { link = "DiagnosticWarn", default = true })
	set(0, "TouchupYapUser", { link = "DiagnosticInfo", default = true })
	set(0, "TouchupYapAssistant", { link = "DiagnosticOk", default = true })
	set(0, "TouchupToolSuccess", { link = "DiagnosticOk", default = true })
	set(0, "TouchupToolError", { link = "DiagnosticError", default = true })
	set(0, "TouchupCheckboxUnchecked", { link = "NonText", default = true })
	set(0, "TouchupCheckboxChecked", { link = "DiagnosticOk", default = true })
	set(0, "TouchupCheckboxPending", { link = "DiagnosticWarn", default = true })
	set(0, "TouchupCheckboxCancelled", { link = "Comment", default = true })
	set(0, "TouchupCheckboxImportant", { link = "DiagnosticError", default = true })
	set(0, "TouchupCheckboxProgress", { link = "DiagnosticInfo", default = true })
	-- Custom checkbox states parse as shortcut links; brackets are redrawn as
	-- overlay virt_text in this group so no link underline shows
	set(0, "TouchupCheckboxBracket", { link = "@markup.list", default = true })
	set(0, "TouchupAdmonitionNote", { link = "DiagnosticInfo", default = true })
	set(0, "TouchupAdmonitionTip", { link = "DiagnosticOk", default = true })
	set(0, "TouchupAdmonitionImportant", { link = "DiagnosticWarn", default = true })
	set(0, "TouchupAdmonitionWarning", { link = "DiagnosticWarn", default = true })
	set(0, "TouchupAdmonitionCaution", { link = "DiagnosticError", default = true })
	set(0, "TouchupDim", { link = "NonText", default = true })
	set(0, "TouchupLinkLabel", { underdotted = true, default = true })
	set(0, "TouchupLinkLabelBold", { bold = true, underdotted = true, default = true })
	set(0, "TouchupLinkLabelItalic", { italic = true, underdotted = true, default = true })
	set(0, "TouchupLinkLabelStrikethrough", { strikethrough = true, underdotted = true, default = true })
	set(0, "TouchupLinkLabelCode", { link = "@markup.raw", default = true })
	set(0, "@markup.quote", { italic = true, default = true })
	-- Earlier versions underlined the heading groups themselves, marker included.
	-- The current version underlines only the heading text (headings.lua), but a
	-- session that outlived the update keeps the old definition: the group is no
	-- longer written, so nothing would remove its underline. Clear it, then set
	-- the styling touchup still owns.
	for _, name in ipairs({ "@markup.heading.1.markdown", "@markup.heading.2.markdown" }) do
		local ok, live = pcall(api.nvim_get_hl, 0, { name = name, link = false })
		if ok and type(live) == "table" and live.underline then
			api.nvim_set_hl(0, name, {})
		end
	end
	set(0, "@markup.heading.1.markdown", { bold = true, default = true })
	-- H1/H2 underlines come from headings.render, which underlines only the
	-- heading text so the underline starts after the "#" marker.
	set(0, "TouchupHeadingUnderline", { underline = true, default = true })
end

return M

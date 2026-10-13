local M = {}

local api = vim.api

local config = require("touchup.config")
local hl = require("touchup.hl")
local bullets = require("touchup.bullets")
local codeblocks = require("touchup.codeblocks")
local commentblocks = require("touchup.commentblocks")
local checkboxes = require("touchup.checkboxes")
local markers = require("touchup.markers")
local quotes = require("touchup.quotes")
local admonitions = require("touchup.admonitions")
local links = require("touchup.links")
local enter = require("touchup.enter")
local yap = require("touchup.yap")

local NAMESPACE = api.nvim_create_namespace("touchup")
local GROUP = api.nvim_create_augroup("Touchup", { clear = true })
local attached = {}

-- Active merged config, set by setup(). The render path and on_win closure
-- read it instead of capturing a per-setup closure, so the render logic can
-- live in a plain function outside setup().
local cfg

-- Rendering: PERSISTENT extmarks cached per buffer by changedtick and rendered
-- range. A plain redraw (j/k over folds, cursor moves, idle) hits the cache
-- in on_win and returns before any tree-sitter query or extmark call — that
-- was the per-redraw cost that made large sessions feel sticky. Marks are
-- cleared and re-rendered only when the buffer changed or a window scrolled
-- outside the rendered range (viewport + margin).
--
-- This mirrors render-markdown's persistent-mark + viewport-cache model,
-- adapted to touchup's decoration provider, which supplies each window's
-- topline/botline for free (no CursorMoved/WinScrolled autocmds to manage).
--
--   RENDER_MARGIN  extra lines above/below the viewport that are also
--                  rendered, so a small scroll is already covered and does
--                  not re-render.
local RENDER_MARGIN = 20

-- bufnr -> { tick, top, bot, pending }
--   tick  changedtick the current marks were rendered at
--   top   first rendered row (0-based, inclusive, viewport - margin)
--   bot   last rendered row (0-based, inclusive, viewport + margin)
--   pending true while a scheduled render is queued (coalescing)
local rendered = {}

--- The union of every window's viewport (0-based, inclusive) showing `bufnr`,
--- plus the first such window (its conceallevel gates links/markers). Returns
--- nil when no window shows the buffer.
local function window_viewports(bufnr)
	local top, bot = math.huge, -1
	local first
	for _, win in ipairs(api.nvim_list_wins()) do
		if api.nvim_win_get_buf(win) == bufnr then
			first = first or win
			local info = vim.fn.getwininfo(win)[1] or {}
			local t = (info.topline or 1) - 1
			local b = (info.botline or 1) - 1
			top = math.min(top, t)
			bot = math.max(bot, b)
		end
	end
	if top == math.huge then
		return nil
	end
	return top, bot, first
end

--- Run every renderer over [top, bot+1) with persistent extmarks, after
--- clearing the namespace. Called from a scheduled callback, never inline in
--- on_win, so a render never blocks the redraw that triggered it.
local function render(bufnr)
	local st = rendered[bufnr]
	if not st or not api.nvim_buf_is_valid(bufnr) then
		return
	end

	local top, bot, win = window_viewports(bufnr)
	if not top then
		-- No window shows this buffer anymore: drop its marks and cache.
		api.nvim_buf_clear_namespace(bufnr, NAMESPACE, 0, -1)
		rendered[bufnr] = nil
		return
	end
	top = math.max(0, top - RENDER_MARGIN)
	bot = bot + RENDER_MARGIN
	local tick = api.nvim_buf_get_changedtick(bufnr)

	api.nvim_buf_clear_namespace(bufnr, NAMESPACE, 0, -1)

	-- get_parser throws if the markdown grammar isn't installed.
	local ok, parser = pcall(vim.treesitter.get_parser, bufnr, "markdown")
	if not ok then
		st.tick, st.top, st.bot = tick, top, bot
		return
	end
	local trees = parser:parse()
	local root = trees and trees[1] and trees[1]:root()
	if not root then
		st.tick, st.top, st.bot = tick, top, bot
		return
	end

	-- botline is the last drawn line, inclusive; render ranges are exclusive.
	local last = bot + 1

	if cfg.bullets.enabled then
		bullets.render(NAMESPACE, bufnr, cfg.bullets.icons, top, last, root)
	end

	if cfg.code_blocks.enabled then
		codeblocks.render(NAMESPACE, bufnr, top, last, root)
	end

	if cfg.comment_blocks.enabled or cfg.yap.enabled then
		commentblocks.render(NAMESPACE, bufnr, top, last, cfg.comment_blocks.enabled, cfg.yap.enabled)
	end

	if cfg.yap.enabled then
		yap.render(NAMESPACE, bufnr, top, last, root)
	end

	if cfg.checkboxes.enabled then
		checkboxes.render(NAMESPACE, bufnr, cfg.checkboxes.icons, top, last, root)
	end

	if cfg.quotes.enabled then
		quotes.render(NAMESPACE, bufnr, top, last, root)
	end

	if cfg.admonitions.enabled then
		admonitions.render(NAMESPACE, bufnr, top, last, root)
	end

	-- When conceallevel > 0, Vim visually removes formatting characters
	-- (*, _, `, ~) which shifts visual column positions relative to
	-- buffer positions. This breaks extmark column coordinates used by
	-- links and markers.
	local conceal = vim.wo[win].conceallevel

	if conceal == 0 and (cfg.links.enabled or cfg.markers.enabled) then
		-- One pass over the inline trees for both renderers. In long yap
		-- sessions most inline regions are off screen.
		local inline = parser:children().markdown_inline
		local itrees = inline and inline:parse()
		local visible = {}
		for _, tree in ipairs(itrees or {}) do
			local srow, _, erow = tree:root():range()
			if erow >= top and srow < last then
				visible[#visible + 1] = tree
			end
		end

		if cfg.links.enabled then
			links.render(NAMESPACE, bufnr, top, last, visible, root)
		end

		if cfg.markers.enabled then
			markers.render(NAMESPACE, bufnr, top, last, visible, root)
		end
	end

	st.tick, st.top, st.bot = tick, top, bot
end

--- Coalesce rapid invalidations (streaming flushes, fast scroll) into one
--- render per event-loop tick.
local function schedule_render(bufnr)
	local st = rendered[bufnr]
	if not st then
		st = { tick = -1, top = 0, bot = 0 }
		rendered[bufnr] = st
	end
	if st.pending then
		return
	end
	st.pending = true
	vim.schedule(function()
		st.pending = false
		render(bufnr)
	end)
end

local function attach_enter(bufnr)
	if not attached[bufnr] then
		attached[bufnr] = true
		enter.setup(bufnr)
	end
end

---Stop rendering and remove touchup's buffer-local mappings and autocmds.
---The command remains available; setup() can enable touchup again.
function M.disable()
	api.nvim_set_decoration_provider(NAMESPACE, {})
	api.nvim_clear_autocmds({ group = GROUP })
	for bufnr in pairs(attached) do
		if api.nvim_buf_is_valid(bufnr) then
			enter.disable(bufnr)
		end
	end
	for _, bufnr in ipairs(api.nvim_list_bufs()) do
		-- Persistent marks do not vanish on their own; drop them.
		api.nvim_buf_clear_namespace(bufnr, NAMESPACE, 0, -1)
		commentblocks.reset(bufnr)
	end
	rendered = {}
	attached = {}
end

---@param user? table
function M.setup(user)
	cfg = config.merge(user)
	hl.setup()
	api.nvim_clear_autocmds({ group = GROUP })

	-- Fresh marks and cache on (re-)setup: a prior setup may have rendered
	-- against different config, and setup() is also the re-enable path.
	for _, bufnr in ipairs(api.nvim_list_bufs()) do
		api.nvim_buf_clear_namespace(bufnr, NAMESPACE, 0, -1)
	end
	rendered = {}

	api.nvim_create_user_command("TouchupDisable", M.disable, { desc = "Disable touchup rendering and mappings" })

	-- `:colorscheme` starts with `:hi clear`, which removes every touchup group,
	-- and a scheme can also re-color the groups ours are built from. Redefine
	-- them (and re-copy the CursorLine backgrounds) after the new theme is in.
	api.nvim_create_autocmd("ColorScheme", {
		group = GROUP,
		callback = hl.setup,
	})

	-- Smart Enter
	if cfg.enter.enabled then
		api.nvim_create_autocmd("FileType", {
			group = GROUP,
			pattern = cfg.filetypes,
			callback = function(args)
				attach_enter(args.buf)
			end,
		})
		-- Re-enable mappings in already-open Markdown buffers after :TouchupDisable.
		for _, bufnr in ipairs(api.nvim_list_bufs()) do
			if api.nvim_buf_is_loaded(bufnr) and vim.tbl_contains(cfg.filetypes, vim.bo[bufnr].filetype) then
				attach_enter(bufnr)
			end
		end
	end

	-- Clean up tracking state when a buffer is deleted. No pattern:
	-- BufDelete matches buffer names, not filetypes, so a filetype pattern
	-- would silently never fire.
	api.nvim_create_autocmd("BufDelete", {
		group = GROUP,
		callback = function(args)
			attached[args.buf] = nil
			commentblocks.clear(args.buf)
			rendered[args.buf] = nil
		end,
	})

	-- Decoration provider: on_win is called every redraw, but it only checks
	-- the cache and schedules a render when the buffer or viewport moved
	-- outside the rendered range. No on_line callback is needed.
	api.nvim_set_decoration_provider(NAMESPACE, {
		on_win = function(_, winid, bufnr, topline, botline)
			if not vim.tbl_contains(cfg.filetypes, vim.bo[bufnr].filetype) then
				return false
			end
			local tick = api.nvim_buf_get_changedtick(bufnr)
			local st = rendered[bufnr]
			if st and st.tick == tick and topline >= st.top and botline <= st.bot then
				return false -- already rendered at this tick for this viewport
			end
			schedule_render(bufnr)
			return false
		end,
	})
end

return M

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
		commentblocks.reset(bufnr)
	end
	attached = {}
end

---@param user? table
function M.setup(user)
	local cfg = config.merge(user)
	hl.setup()
	api.nvim_clear_autocmds({ group = GROUP })
	api.nvim_create_user_command("TouchupDisable", M.disable, { desc = "Disable touchup rendering and mappings" })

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
		end,
	})

	-- Decoration provider: on_win covers every drawn line, so no on_line
	-- callback is needed. Tree-sitter owns the incremental parse cache; parse()
	-- updates it after edits and is a cheap no-op when the buffer is unchanged.
	api.nvim_set_decoration_provider(NAMESPACE, {
		on_win = function(_, winid, bufnr, topline, botline)
			if not vim.tbl_contains(cfg.filetypes, vim.bo[bufnr].filetype) then
				return false
			end

			-- get_parser throws if the markdown grammar isn't installed
			local ok, parser = pcall(vim.treesitter.get_parser, bufnr, "markdown")
			if not ok then
				return false
			end

			local trees = parser:parse()
			local root = trees and trees[1] and trees[1]:root()
			if not root then
				return false
			end

			-- botline is the last drawn line, inclusive; render ranges are exclusive
			local last = botline + 1

			if cfg.bullets.enabled then
				bullets.render(NAMESPACE, bufnr, cfg.bullets.icons, topline, last, root)
			end

			if cfg.code_blocks.enabled then
				codeblocks.render(NAMESPACE, bufnr, topline, last, root)
			end

			if cfg.comment_blocks.enabled or cfg.yap.enabled then
				commentblocks.render(NAMESPACE, bufnr, topline, last, cfg.comment_blocks.enabled, cfg.yap.enabled)
			end

			if cfg.yap.enabled then
				yap.render(NAMESPACE, bufnr, topline, last, root)
			end

			if cfg.checkboxes.enabled then
				checkboxes.render(NAMESPACE, bufnr, cfg.checkboxes.icons, topline, last, root)
			end

			if cfg.quotes.enabled then
				quotes.render(NAMESPACE, bufnr, topline, last, root)
			end

			if cfg.admonitions.enabled then
				admonitions.render(NAMESPACE, bufnr, topline, last, root)
			end

			-- When conceallevel > 0, Vim visually removes formatting characters
			-- (*, _, `, ~) which shifts visual column positions relative to
			-- buffer positions. This breaks extmark column coordinates used by
			-- links and markers.
			local conceal = vim.wo[winid].conceallevel

			if conceal == 0 and (cfg.links.enabled or cfg.markers.enabled) then
				-- One pass over the inline trees for both renderers. In long yap
				-- sessions most inline regions are off screen.
				local inline = parser:children().markdown_inline
				local itrees = inline and inline:parse()
				local visible = {}
				for _, tree in ipairs(itrees or {}) do
					local srow, _, erow = tree:root():range()
					if erow >= topline and srow < last then
						visible[#visible + 1] = tree
					end
				end

				if cfg.links.enabled then
					links.render(NAMESPACE, bufnr, topline, last, visible, root)
				end

				if cfg.markers.enabled then
					markers.render(NAMESPACE, bufnr, topline, last, visible, root)
				end
			end
		end,
	})
end

return M

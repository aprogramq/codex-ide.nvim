local M = {}
local max_selection_chars = 40000
local max_open_tabs = 100

local function canonical(path)
	local resolved = vim.uv.fs_realpath(path)
	if not resolved then
		local parent = vim.uv.fs_realpath(vim.fs.dirname(path))
		if parent then
			resolved = vim.fs.joinpath(parent, vim.fs.basename(path))
		end
	end

	return vim.fs.normalize(resolved or path, { expand_env = false })
end

function M.root(path)
	if type(path) ~= "string" or path == "" then
		return nil
	end

	return vim.fn.tolower(canonical(path))
end

local function describe(buf, prefix)
	if not vim.bo[buf].buflisted or vim.bo[buf].buftype ~= "" or vim.bo[buf].binary then
		return nil
	end

	local name = vim.api.nvim_buf_get_name(buf)
	if name == "" or name:find("://", 1, true) then
		return nil
	end

	local path = canonical(name)
	if not vim.startswith(vim.fn.tolower(path), prefix) then
		return nil
	end

	return {
		label = vim.fs.basename(path),
		path = path:sub(#prefix + 1),
		fsPath = path,
	}
end

local function position(mark, inclusive_end)
	local row, col = mark[2], mark[3]
	local line = vim.fn.getline(row)
	local offset = math.max(0, col - 1)

	if inclusive_end then
		offset = col
	end

	return {
		line = row - 1,
		character = vim.str_utfindex(line, "utf-16", math.min(offset, #line), false),
	}
end

local function selection_ranges(regions, blockwise)
	if not blockwise then
		return {
			{
				start = position(regions[1][1], false),
				["end"] = position(regions[#regions][2], true),
			},
		}
	end

	local ranges = {}
	for _, region in ipairs(regions) do
		table.insert(ranges, {
			start = position(region[1], false),
			["end"] = position(region[2], true),
		})
	end

	return ranges
end

local function read_selection()
	local cursor = vim.fn.getpos(".")
	local mode = vim.fn.mode()

	if mode ~= "v" and mode ~= "V" and mode ~= "\22" then
		local point = position(cursor, false)
		return { { start = point, ["end"] = point } }, ""
	end

	local anchor = vim.fn.getpos("v")
	local options = { type = mode, exclusive = vim.o.selection == "exclusive" }
	local lines = vim.fn.getregion(anchor, cursor, options)
	local text = table.concat(lines, "\n")
	if #text > max_selection_chars then
		text = vim.fn.strcharpart(text, 0, max_selection_chars + 1)
	end

	local blockwise = mode == "\22" and #lines <= max_selection_chars
	options.eol = true
	options.bounds = not blockwise
	local regions = vim.fn.getregionpos(anchor, cursor, options)

	return selection_ranges(regions, blockwise), text
end

function M.current_root()
	return M.root(vim.fn.getcwd())
end

function M.collect(root)
	if not root or root ~= M.current_root() then
		return nil
	end

	local current = vim.api.nvim_get_current_buf()
	local prefix = root:gsub("/$", "") .. "/"
	local context = { openTabs = {} }

	local active = describe(current, prefix)
	if active then
		active.selections, active.activeSelectionContent = read_selection()
		active.selection = active.selections[1]
		context.activeFile = active
	end

	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if #context.openTabs >= max_open_tabs then
			break
		end

		local file = buf ~= current and describe(buf, prefix)
		if file then
			table.insert(context.openTabs, file)
		end
	end

	if not context.activeFile and #context.openTabs == 0 then
		return nil
	end

	return context
end

return M

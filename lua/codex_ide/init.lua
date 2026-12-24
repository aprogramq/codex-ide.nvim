local M = {}
local session

function M.start()
	if session and session.running then
		return
	end
	if vim.fn.has("win32") == 0 then
		vim.notify("Codex IDE requires Windows named pipes", vim.log.levels.ERROR)
		return
	end

	session = { running = true }
	require("codex_ide.router").start(session)
end

function M.stop()
	if not session then
		return
	end

	session.running = false
	if session.stop then
		session.stop()
	end
	session = nil
end

function M.status()
	return session and session.status or "Stopped"
end

function M.setup()
	local group = vim.api.nvim_create_augroup("CodexIde", { clear = true })

	vim.api.nvim_create_autocmd({ "FocusGained", "DirChanged", "TabEnter", "WinEnter" }, {
		group = group,
		callback = function()
			if session and session.running then
				session.focus()
			end
		end,
	})

	vim.api.nvim_create_autocmd("VimLeavePre", { group = group, callback = M.stop })

	vim.api.nvim_create_user_command("CodexIdeStart", M.start, {})
	vim.api.nvim_create_user_command("CodexIdeStop", M.stop, {})
	vim.api.nvim_create_user_command("CodexIdeStatus", function()
		print("Codex IDE: " .. M.status())
	end, {})

	M.start()
end

return M

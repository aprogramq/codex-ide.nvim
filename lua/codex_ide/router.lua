local context = require("codex_ide.context")
local transport = require("codex_ide.transport")

local M = {}

local function failure(id, reason)
	return {
		type = "response",
		requestId = id,
		resultType = "error",
		error = reason,
	}
end

local function reply(id, root)
	local ok, snapshot = pcall(context.collect, root)
	if not ok then
		vim.notify("Codex IDE: " .. tostring(snapshot), vim.log.levels.ERROR)
		return failure(id, "context-unavailable")
	end

	if not snapshot then
		return failure(id, "no-client-found")
	end

	return {
		type = "response",
		requestId = id,
		resultType = "success",
		result = { type = "broadcast", ideContext = snapshot },
	}
end

local function serve(session)
	local editors = {}
	local pending = {}
	local local_focus = vim.uv.hrtime()

	session.focus = function()
		local_focus = vim.uv.hrtime()
	end

	local function find_editor(root)
		local newest = 0
		if root == context.current_root() then
			newest = local_focus
		end

		local selected
		for editor, focus in pairs(editors) do
			if editor.root == root and focus > newest then
				newest = focus
				selected = editor
			end
		end

		return selected
	end

	local function dispatch(client, message)
		local id = message.requestId
		if type(id) ~= "string" or client.request_id or pending[id] then
			client.close()
			return
		end

		if message.method ~= "ide-context" then
			client.send(failure(id, "no-handler-for-request"))
			return
		end

		if message.version ~= 0 then
			client.send(failure(id, "request-version-mismatch"))
			return
		end

		local params = message.params
		if type(params) ~= "table" or type(params.workspaceRoot) ~= "string" or params.workspaceRoot == "" then
			client.send(failure(id, "no-client-found"))
			return
		end

		local root = context.root(params.workspaceRoot)
		local editor = find_editor(root)
		client.request_id = id

		if editor then
			pending[id] = { client = client, editor = editor }
			editor.send({ type = "nvim-context", requestId = id, root = root })
		else
			client.send(reply(id, root))
		end
	end

	local function receive(client, message)
		if message.type == "nvim-hello" then
			client.send({ type = "nvim-ready" })
		elseif message.type == "nvim-focus" and type(message.root) == "string" then
			client.registered = true
			client.root = message.root
			editors[client] = vim.uv.hrtime()
		elseif message.type == "response" then
			local request = pending[message.requestId]
			if request and request.editor == client then
				pending[message.requestId] = nil
				request.client.send(message)
			end
		elseif message.type == "request" then
			dispatch(client, message)
		end
	end

	local function disconnect(client)
		editors[client] = nil
		if client.request_id then
			pending[client.request_id] = nil
		end

		for id, request in pairs(pending) do
			if request.editor == client then
				pending[id] = nil
				request.client.send(failure(id, "client-disconnected"))
			end
		end
	end

	return transport.listen(receive, disconnect)
end

local function join(session, reconnect)
	local server
	local handshake_timer

	session.focus = function()
		if server then
			server.send({ type = "nvim-focus", root = context.current_root() })
		end
	end

	local function connected(client)
		client.send({ type = "nvim-hello" })
		handshake_timer = vim.defer_fn(function()
			handshake_timer = nil
			session.status = "Codex IPC is in use by another application"
			client.close()
		end, 1500)
	end

	local function cancel_timeout()
		if handshake_timer then
			handshake_timer:close()
			handshake_timer = nil
		end
	end

	local function receive(client, message)
		if message.type == "nvim-ready" then
			cancel_timeout()
			server = client
			session.status = "Connected to another Neovim instance"
			session.focus()
		elseif server and message.type == "nvim-context" then
			server.send(reply(message.requestId, message.root))
		end
	end

	return transport.connect(connected, receive, function()
		cancel_timeout()
		if not session.running then
			return
		end

		local delay = 5000
		if server then
			delay = 200
			server = nil
			session.status = "Reconnecting to Codex IPC"
		end

		vim.defer_fn(reconnect, delay)
	end)
end

function M.start(session)
	local stop, err, code = serve(session)
	if stop then
		session.status = "Listening for Codex CLI"
		session.stop = stop
	elseif code == "EADDRINUSE" then
		session.status = "Connecting to Codex IPC"
		session.stop = join(session, function()
			if session.running then
				M.start(session)
			end
		end)
	else
		session.running = false
		session.status = tostring(err)
		vim.notify("Codex IDE: " .. session.status, vim.log.levels.ERROR)
	end
end

return M

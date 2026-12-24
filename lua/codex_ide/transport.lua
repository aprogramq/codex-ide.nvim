local M = {}
local endpoint = [[\\.\pipe\codex-ipc]]
local max_frame = 8 * 1024 * 1024

local function encode(message)
	local body = vim.json.encode(message)
	local size = #body
	local header = string.char(
		size % 256,
		math.floor(size / 256) % 256,
		math.floor(size / 65536) % 256,
		math.floor(size / 16777216)
	)

	return header .. body
end

local function frame_size(data)
	local a, b, c, d = data:byte(1, 4)
	return a + b * 256 + c * 65536 + d * 16777216
end

local function connection(pipe, on_message, on_close)
	local client = {}
	local data = ""

	function client.close()
		if pipe:is_closing() then
			return
		end

		pipe:close()
		on_close(client)
	end

	local function on_write(err)
		if err then
			client.close()
		end
	end

	function client.send(message)
		if pipe:is_closing() then
			return
		end

		local written = pipe:write(encode(message), vim.schedule_wrap(on_write))
		if not written then
			client.close()
		end
	end

	local function receive(err, chunk)
		if pipe:is_closing() then
			return
		end

		if err or not chunk then
			client.close()
			return
		end

		data = data .. chunk

		while #data >= 4 do
			local size = frame_size(data)
			if size > max_frame then
				client.close()
				return
			end

			if #data < size + 4 then
				return
			end

			local ok, message = pcall(vim.json.decode, data:sub(5, size + 4))
			data = data:sub(size + 5)
			if not ok or type(message) ~= "table" then
				client.close()
				return
			end

			on_message(client, message)
			if pipe:is_closing() then
				return
			end
		end
	end

	pipe:read_start(vim.schedule_wrap(receive))
	return client
end

function M.listen(on_message, on_close)
	local server = vim.uv.new_pipe(false)
	local bound, err, code = server:bind(endpoint)
	if not bound then
		server:close()
		return nil, err, code
	end

	local clients = {}
	local function disconnected(client)
		clients[client] = nil
		on_close(client)
	end

	local function accept(accept_error)
		if accept_error or server:is_closing() then
			return
		end

		local pipe = vim.uv.new_pipe(false)
		if not server:accept(pipe) then
			pipe:close()
			return
		end

		local client = connection(pipe, on_message, disconnected)
		clients[client] = true
		vim.defer_fn(function()
			if not client.registered then
				client.close()
			end
		end, 5000)
	end

	local listening, listen_error = server:listen(16, vim.schedule_wrap(accept))
	if not listening then
		server:close()
		return nil, listen_error
	end

	return function()
		server:close()
		for client in pairs(clients) do
			client.close()
		end
	end
end

function M.connect(on_connect, on_message, on_close)
	local pipe = vim.uv.new_pipe(false)
	local client

	local function connected(err)
		if pipe:is_closing() then
			return
		end

		if err then
			pipe:close()
			on_close()
			return
		end

		client = connection(pipe, on_message, on_close)
		on_connect(client)
	end

	pipe:connect(endpoint, vim.schedule_wrap(connected))

	return function()
		if client then
			client.close()
		elseif not pipe:is_closing() then
			pipe:close()
		end
	end
end

return M

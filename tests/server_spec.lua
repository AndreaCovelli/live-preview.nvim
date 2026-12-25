local server = require("livepreview.server")
local uv = vim.uv
local temp = vim.fn.tempname()
vim.fn.mkdir(temp .. "/root/docs", "p")
vim.fn.writefile({ "safe" }, temp .. "/root/docs/index.html")
vim.fn.writefile({ "secret" }, temp .. "/secret")
assert(uv.fs_symlink(temp .. "/root", temp .. "/linked-root"))
assert(uv.fs_symlink(temp .. "/secret", temp .. "/root/escape"))
assert(uv.fs_symlink(temp .. "/root/docs", temp .. "/root/safe"))

local instance = server.Server:new(temp .. "/linked-root")
assert(instance:routes("/safe/index.html"))
assert(not instance:routes("/escape"))
assert(not instance:routes("/../secret"))

vim.fn.writefile({ "original" }, temp .. "/root/note.md")
assert(uv.fs_symlink(temp .. "/root/note.md", temp .. "/root/alias.md"))
local buf = vim.fn.bufadd(temp .. "/root/note.md")
vim.fn.bufload(buf)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "unsaved" })
local client = {
	is_closing = function()
		return false
	end,
}
server.client_paths[client] = { url = "/alias.md", path = temp .. "/root/alias.md" }
local send_json = server.websocket.send_json
local message
server.websocket.send_json = function(_, value)
	message = value
end
assert(instance:send_buffer(client, buf, true))
assert(message.filepath == "/alias.md" and message.content == "unsaved")
assert(uv.fs_unlink(temp .. "/root/alias.md"))
assert(uv.fs_symlink(temp .. "/secret", temp .. "/root/alias.md"))
assert(not instance:send_buffer(client, buf, true))
server.websocket.send_json = send_json
server.client_paths[client] = nil
vim.api.nvim_buf_delete(buf, { force = true })

local request = server.handler.request(nil, "GET /docs?raw&x=1 HTTP/1.1\r\n\r\n")
assert(request.path == "/docs" and request.raw and request.query == "raw&x=1")
local send = server.handler.send_http_response
local location
server.handler.send_http_response = function(_, _, _, _, headers)
	location = headers.Location
end
server.handler.serve_dir(nil, temp .. "/root/docs", "/docs", nil, nil, true, request.query, function(name)
	return instance:routes("/docs/" .. name)
end)
assert(location == "/docs/?raw&x=1")

-- Text that browsers would download is shown as plain text, binary data is not
local shown = {
	["cards.csv"] = "a,b\n",
	["cards.tsv"] = "a\tb\n",
	["LICENSE"] = "text\n",
	["notes.unknown"] = "text\n",
}
local kept = {
	["data.unknown"] = { "a\0b", "application/octet-stream" },
	["picture.png"] = { "text", "image/png" },
}
local function served_type(name, content)
	local path = temp .. "/root/" .. name
	local file = assert(io.open(path, "wb"))
	file:write(content)
	file:close()
	local content_type
	server.handler.send_http_response = function(_, status, type)
		assert(status == "200 OK")
		content_type = type
	end
	server.handler.serve_file(nil, path)
	assert(vim.wait(1000, function()
		return content_type ~= nil
	end))
	return content_type
end
for name, content in pairs(shown) do
	assert(served_type(name, content) == "text/plain; charset=UTF-8", name)
end
for name, case in pairs(kept) do
	assert(served_type(name, case[1]) == case[2], name)
end
server.handler.send_http_response = send
instance:stop()
vim.fn.delete(temp, "rf")

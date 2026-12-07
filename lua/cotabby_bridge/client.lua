-- Newline-delimited JSON client over a Unix domain socket.
--
-- Why a Unix socket instead of loopback TCP:
--   * no ephemeral port to discover, collide with, or leak;
--   * unreachable from another host, and the socket file's mode is enforced by the kernel;
--   * connection identity is a path, so there is no token handshake.
--
-- The client owns reconnect/backoff and framing only. It hands decoded messages to `on_message`
-- on the main loop (via `vim.schedule`) so callers may freely touch buffers and windows.
local M = {}

local uv = vim.uv or vim.loop

local Client = {}
Client.__index = Client

function M.new(opts)
  return setmetatable({
    path = opts.path,
    protocol = opts.protocol or 2,
    on_message = opts.on_message,
    on_connect = opts.on_connect,
    on_disconnect = opts.on_disconnect,
    reconnect_min_ms = opts.reconnect_min_ms or 500,
    reconnect_max_ms = opts.reconnect_max_ms or 5000,
    pipe = nil,
    connected = false,
    stopped = false,
    buffer = "",
    reconnect_ms = nil,
    reconnect_scheduled = false,
  }, Client)
end

function Client:connect()
  if self.stopped or self.pipe then
    return
  end
  local pipe = uv.new_pipe(false)
  self.pipe = pipe
  self.buffer = ""

  pipe:connect(self.path, function(err)
    if err then
      self:_handle_close(err)
      return
    end
    self.connected = true
    self.reconnect_ms = nil

    pipe:read_start(function(read_err, data)
      if read_err then
        self:_handle_close(read_err)
        return
      end
      if data == nil then
        self:_handle_close("eof")
        return
      end
      self:_ingest(data)
    end)

    self:send({
      type = "hello",
      protocol = self.protocol,
      client = { name = "nvim", version = "0.1.0" },
      -- `streaming = false`: this plugin paints the final suggestion only; partials would just
      -- repaint the same virtual text. `extraContext = true`: it forwards OpenCode's bounded
      -- conversation transcript when it is editing OpenCode's prompt file.
      capabilities = { streaming = false, extraContext = true },
    })
    if self.on_connect then
      self.on_connect()
    end
  end)
end

function Client:_ingest(data)
  self.buffer = self.buffer .. data
  while true do
    local newline = self.buffer:find("\n", 1, true)
    if not newline then
      break
    end
    local line = self.buffer:sub(1, newline - 1)
    self.buffer = self.buffer:sub(newline + 1)
    if #line > 0 then
      self:_dispatch(line)
    end
  end
end

function Client:_dispatch(line)
  local ok, message = pcall(vim.json.decode, line)
  if not ok or type(message) ~= "table" then
    return
  end
  -- libuv callbacks run inside the main loop, but scheduling keeps buffer/window mutations on
  -- the same path as ordinary editor work and avoids reentrancy surprises.
  vim.schedule(function()
    if self.on_message then
      self.on_message(message)
    end
  end)
end

function Client:send(message)
  if not self.pipe or not self.connected then
    return false
  end
  local ok, encoded = pcall(vim.json.encode, message)
  if not ok then
    return false
  end
  self.pipe:write(encoded .. "\n")
  return true
end

function Client:_handle_close(err)
  local was_connected = self.connected
  self.connected = false
  if self.pipe then
    pcall(function()
      self.pipe:read_stop()
      self.pipe:close()
    end)
    self.pipe = nil
  end
  if was_connected and self.on_disconnect then
    vim.schedule(function()
      self.on_disconnect(err)
    end)
  end
  self:_schedule_reconnect()
end

function Client:_schedule_reconnect()
  if self.stopped or self.reconnect_scheduled then
    return
  end
  self.reconnect_scheduled = true
  local delay = self.reconnect_ms or self.reconnect_min_ms
  -- Exponential backoff so a missing Cotabby does not spin the event loop.
  self.reconnect_ms = math.min(delay * 2, self.reconnect_max_ms)
  vim.defer_fn(function()
    self.reconnect_scheduled = false
    if self.stopped then
      return
    end
    self:connect()
  end, delay)
end

function Client:close()
  self.stopped = true
  self.connected = false
  if self.pipe then
    pcall(function()
      self.pipe:read_stop()
      self.pipe:close()
    end)
    self.pipe = nil
  end
end

return M

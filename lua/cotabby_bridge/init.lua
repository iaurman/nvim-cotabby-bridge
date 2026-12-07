-- Cotabby <-> Neovim bridge: context reporting, ghost rendering, and accept application.
--
-- Division of responsibility (see NVIM_BRIDGE.md):
--   * Neovim knows the buffer, so it reports bounded text and paints the ghost.
--   * Cotabby knows the engines and owns the accept gesture, so the plugin registers NO keymap.
--     When the user accepts, Cotabby sends { type = "accept", text = ... } and we write the bytes.
--
-- This means the plugin composes cleanly with nvim-cmp / LuaSnip: while no Cotabby ghost is live,
-- Cotabby never consumes Tab, so the user's existing confirm mapping keeps working untouched.
local config = require("cotabby_bridge.config")
local client_module = require("cotabby_bridge.client")

local M = {}

M.client = nil
M.sequence = 0
M._suggestion = nil
M._debounce_generation = 0
M._want_running = false
M._applying = false
M._ready_notified = false

local function opts()
  return config.options
end

local function notify(message, level)
  vim.notify("[cotabby] " .. message, level or vim.log.levels.INFO)
end

local function eligible(bufnr)
  local options = opts()
  if not options.enabled then
    return false
  end
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  if vim.bo[bufnr].buftype ~= "" then
    return false
  end
  local filetype = vim.bo[bufnr].filetype
  if options.filetypes and not vim.tbl_contains(options.filetypes, filetype) then
    return false
  end
  if vim.tbl_contains(options.excluded_filetypes, filetype) then
    return false
  end
  return true
end

-- MARK: context collection -------------------------------------------------

local function collect(bufnr)
  local options = opts()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local row, col = cursor[1], cursor[2] -- row 1-based, col 0-based byte
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  if row < 1 or row > line_count then
    return nil
  end

  -- Fetch only the windows we need. `col` is a 0-based byte offset, so Lua's 1-based `sub`
  -- bounds are `1..col` for the prefix and `col+1` onward for the tail.
  local before = vim.api.nvim_buf_get_lines(bufnr, 0, row - 1, false)
  local current_line = vim.api.nvim_buf_get_lines(bufnr, row - 1, row, false)[1] or ""
  local prefix = table.concat(before, "\n")
  if #before > 0 then
    prefix = prefix .. "\n"
  end
  prefix = prefix .. current_line:sub(1, col)

  local suffix = current_line:sub(col + 1)
  local after = vim.api.nvim_buf_get_lines(bufnr, row, math.min(line_count, row + 200), false)
  if #after > 0 then
    suffix = suffix .. "\n" .. table.concat(after, "\n")
  end

  -- Bound both sides. The prefix keeps its tail (nearest the caret); the suffix keeps its head.
  if #prefix > options.max_prefix_chars then
    prefix = prefix:sub(-options.max_prefix_chars)
  end
  if #suffix > options.max_suffix_chars then
    suffix = suffix:sub(1, options.max_suffix_chars)
  end

  return {
    type = "context",
    protocol = 2,
    filetype = vim.bo[bufnr].filetype,
    path = vim.api.nvim_buf_get_name(bufnr),
    line = row,
    column = col,
    prefix = prefix,
    suffix = suffix,
    applicationName = vim.env.TERM_PROGRAM,
    -- Present only when this nvim is OpenCode's external prompt editor; nil is omitted from JSON.
    extraContext = require("cotabby_bridge.opencode").context(),
  }
end

local function send_context()
  if not M.client then
    return
  end
  local bufnr = vim.api.nvim_get_current_buf()
  if not eligible(bufnr) then
    return
  end
  local payload = collect(bufnr)
  if not payload then
    return
  end
  M.sequence = M.sequence + 1
  payload.sequence = M.sequence
  M.client:send(payload)
end

local function schedule_context()
  local generation = M._debounce_generation + 1
  M._debounce_generation = generation
  vim.defer_fn(function()
    if generation ~= M._debounce_generation then
      return
    end
    if M._applying then
      return
    end
    send_context()
  end, opts().debounce_ms)
end

-- MARK: buffer events ------------------------------------------------------

local function on_change(bufnr)
  if not eligible(bufnr) then
    return
  end
  -- While an accept is landing we must NOT clear the ghost or ask for a new request: Cotabby is
  -- about to send the remaining tail, and the buffer change came from our own insertion.
  if M._applying then
    return
  end
  M._suggestion = nil
  require("cotabby_bridge.ghost").clear(bufnr)
  schedule_context()
end

local function on_leave()
  M._suggestion = nil
  require("cotabby_bridge.ghost").clear(0)
  if M.client then
    M.client:send({ type = "dismiss" })
  end
end

-- MARK: incoming messages --------------------------------------------------

-- Inserts `text` synchronously at the cursor and leaves the cursor after it.
--
-- Synchronous (not `feedkeys`) on purpose: Cotabby sends the remaining tail right after a word
-- accept, and the ghost for it must be anchored at the *new* caret. `feedkeys` only applies on a
-- later loop turn, which would race that next message.
local function insert_at_cursor(text)
  if not text or text == "" then
    return
  end
  local bufnr = vim.api.nvim_get_current_buf()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local row, col = cursor[1], cursor[2]
  local lines = vim.split(text, "\n", { plain = true })
  vim.api.nvim_buf_set_text(bufnr, row - 1, col, row - 1, col, lines)
  local new_row = row + #lines - 1
  local new_col = (#lines == 1) and (col + #lines[1]) or #lines[#lines]
  vim.api.nvim_win_set_cursor(0, { new_row, new_col })
end

local function apply_accept(message)
  if vim.fn.mode():sub(1, 1) ~= "i" then
    -- The ghost only exists in insert mode; if it is gone, do not interpret the text as normal
    -- commands.
    return
  end
  M._applying = true
  insert_at_cursor(message.text or "")
  vim.defer_fn(function()
    M._applying = false
  end, 120)
end

-- Replies echo the sequence of the context they answer. A reply whose sequence is not the one we
-- last sent belongs to a caret position the user has already left, so applying it would write
-- bytes at the wrong place. `nil` sequences (a few `hide`/`error` paths) are accepted as current.
local function is_current(message)
  return message.sequence == nil or message.sequence == M.sequence
end

local function on_message(message)
  local kind = message.type
  if kind == "hello_ok" then
    if not M._ready_notified then
      M._ready_notified = true
      notify("connected to Cotabby", vim.log.levels.DEBUG)
    end
    return
  end

  if kind == "suggestion" then
    if not is_current(message) then
      return
    end
    M._suggestion = { sequence = message.sequence, text = message.text }
    require("cotabby_bridge.ghost").show(0, message.text, opts().ghost_hl)
    return
  end

  if kind == "hide" then
    if not is_current(message) then
      return
    end
    M._suggestion = nil
    require("cotabby_bridge.ghost").clear(0)
    return
  end

  if kind == "accept" then
    if not is_current(message) then
      return
    end
    apply_accept(message)
    M._suggestion = nil
    require("cotabby_bridge.ghost").clear(0)
    return
  end

  if kind == "error" then
    if is_current(message) then
      notify(tostring(message.message), vim.log.levels.WARN)
    end
  end
end

-- MARK: lifecycle ----------------------------------------------------------

local function handle_disconnect()
  if M.client then
    M.client:close()
    M.client = nil
  end
  M._suggestion = nil
  M._ready_notified = false
  require("cotabby_bridge.ghost").clear(0)
  if not M._want_running then
    return
  end
  -- Re-read discovery on reconnect: Cotabby may have restarted, or another build (Dev vs
  -- production) may now own the socket path.
  vim.defer_fn(function()
    if M._want_running and not M.client then
      M.start()
    end
  end, 1000)
end

function M.start()
  if M.client then
    return
  end
  M._want_running = true

  local socket = config.discovery() or opts().socket_path

  if not socket or socket == "" then
    -- Cotabby is not running yet (or still starting). Retry discovery.
    vim.defer_fn(function()
      if M._want_running and not M.client then
        M.start()
      end
    end, 1000)
    return
  end

  M.client = client_module.new({
    path = socket,
    protocol = config.protocol,
    reconnect_min_ms = opts().reconnect_min_ms,
    reconnect_max_ms = opts().reconnect_max_ms,
    on_message = on_message,
    on_disconnect = handle_disconnect,
  })
  M.client:connect()
end

function M.stop()
  M._want_running = false
  if M.client then
    M.client:close()
    M.client = nil
  end
  M._suggestion = nil
  require("cotabby_bridge.ghost").clear(0)
end

-- Public status helper for `:CotabbyBridge status`.
function M.status()
  return {
    running = M.client ~= nil and M.client.connected == true,
    sequence = M.sequence,
    has_suggestion = M._suggestion ~= nil,
  }
end

-- Manual accept, for users who want a command (no default keymap is installed).
function M.accept()
  if not M._suggestion then
    return false
  end
  vim.api.nvim_feedkeys(M._suggestion.text, "n", false)
  M._suggestion = nil
  require("cotabby_bridge.ghost").clear(0)
  -- The whole ghost is now in the buffer, so Cotabby's buffered tail for this context is stale.
  -- Tell it to drop the tail: otherwise the next global accept would insert the same text again
  -- (and the accept tap would still be armed for it).
  if M.client then
    M.client:send({ type = "dismiss" })
  end
  return true
end

local augroup = vim.api.nvim_create_augroup("CotabbyBridge", { clear = true })

function M.setup(user_opts)
  config.setup(user_opts)
  -- Insert-mode text changes only. `TextChanged` (normal mode) is deliberately excluded: the
  -- bridge is an insert-mode completion surface, and reacting to undo/put in normal mode would
  -- request a ghost that no accept key can apply.
  vim.api.nvim_create_autocmd({ "TextChangedI", "TextChangedP" }, {
    group = augroup,
    callback = function(args)
      on_change(args.buf)
    end,
  })
  -- Pure cursor movement changes where the ghost must be anchored (and invalidates the context),
  -- even when no text changed.
  vim.api.nvim_create_autocmd("CursorMovedI", {
    group = augroup,
    callback = function()
      if M._applying then
        return
      end
      M._suggestion = nil
      require("cotabby_bridge.ghost").clear(0)
      schedule_context()
    end,
  })
  vim.api.nvim_create_autocmd("InsertLeave", {
    group = augroup,
    callback = function()
      on_leave()
    end,
  })
  vim.api.nvim_create_autocmd("BufLeave", {
    group = augroup,
    callback = function()
      on_leave()
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = augroup,
    callback = function()
      M.stop()
    end,
  })

  if opts().enabled then
    M.start()
  else
    M.stop()
  end
end

return M

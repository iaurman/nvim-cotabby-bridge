-- Configuration for the Cotabby <-> Neovim bridge.
--
-- The plugin is intentionally thin: all completion policy lives in Cotabby. These options only
-- decide how the plugin *talks* to Cotabby and how it paints the ghost. Keep it that way; adding
-- prompt or model settings here would fork the behavior the AX path already owns.
local M = {}

M.defaults = {
  -- Master switch. Set false to load the plugin without connecting.
  enabled = true,

  -- Cotabby writes this file on launch: { "socket": "<path>", "protocol": 2 }.
  discovery_path = vim.fn.expand("~/Library/Application Support/Cotabby/bridge.json"),

  -- Used only when the discovery file is missing (e.g. manual testing against a fixed listener).
  -- Same path the Cotabby app binds and writes into bridge.json.
  socket_path = vim.fn.expand("~/Library/Application Support/Cotabby/bridge.sock"),

  -- How long to wait after the last buffer change before telling Cotabby the new context.
  -- Cotabby applies its own generation debounce on top of this; keep this small.
  debounce_ms = 50,

  -- Bounded context windows. Mirrors Cotabby's own 14k prefix window so we never ship more than
  -- the app could use.
  max_prefix_chars = 14000,
  max_suffix_chars = 2000,

  -- Highlight group for the inline ghost text.
  ghost_hl = "Comment",

  -- nil = every filetype. A list limits the plugin to those filetypes.
  filetypes = nil,

  -- Filetypes where a terminal-driven ghost is never wanted (file explorers, prompts, ...).
  excluded_filetypes = {
    "TelescopePrompt",
    "TelescopeResults",
    "NvimTree",
    "neo-tree",
    "oil",
    "gitcommit",
  },

  -- Reconnect backoff (doubles to reconnect_max_ms) when Cotabby is not running yet.
  reconnect_min_ms = 500,
  reconnect_max_ms = 5000,
}

-- Version of the wire protocol this plugin speaks. Kept here so the discovery check and the
-- client's `hello` can never disagree.
M.protocol = 2

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  return M.options
end

local warned_protocol_mismatch = false

-- Reads the discovery file written by Cotabby. Returns the Unix socket path or nil.
function M.discovery()
  local path = M.options.discovery_path
  if not path then
    return nil
  end
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok or not lines or #lines == 0 then
    return nil
  end
  local decoded_ok, decoded = pcall(vim.json.decode, table.concat(lines, "\n"))
  if not decoded_ok or type(decoded) ~= "table" then
    return nil
  end
  if type(decoded.socket) ~= "string" or decoded.socket == "" then
    return nil
  end
  -- A mismatch is rejected by the server's `hello` too, but there the connection just closes. Warn
  -- once here so "it silently never connects" has a visible cause.
  if type(decoded.protocol) == "number"
    and decoded.protocol ~= M.protocol
    and not warned_protocol_mismatch
  then
    warned_protocol_mismatch = true
    vim.notify(
      string.format(
        "[cotabby] protocol mismatch: Cotabby speaks v%d, this plugin speaks v%d",
        decoded.protocol,
        M.protocol
      ),
      vim.log.levels.WARN
    )
  end
  return decoded.socket
end

return M

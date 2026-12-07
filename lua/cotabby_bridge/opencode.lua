-- Conversation hand-off from the OpenCode TUI plugin.
--
-- OpenCode's "open external editor" writes the prompt to `$TMPDIR/<digits>.md` and spawns `$EDITOR`
-- as a child of the TUI process. The TUI plugin therefore sets `COTABBY_OPENCODE_CONTEXT`
-- (inherited by that child) and keeps a 0600 JSON file with the session's recent conversation.
--
-- This module returns the excerpt only while nvim is editing OpenCode's prompt file, so a normal
-- nvim session never picks up a stale transcript left behind by the TUI.
local M = {}

local STALE_SECONDS = 600

local function is_opencode_prompt_buffer()
  local name = vim.api.nvim_buf_get_name(0)
  if name == "" then
    return false
  end
  local absolute = vim.fn.resolve(vim.fn.fnamemodify(name, ":p"))
  local tmp = vim.fn.resolve(vim.fn.fnamemodify(vim.env.TMPDIR or "/tmp", ":p"))
  tmp = tmp:gsub("/+$", "")
  if absolute:sub(1, #tmp + 1) ~= tmp .. "/" then
    return false
  end
  -- OpenCode names the editor file `${Date.now()}.md`.
  return absolute:match("/%d+%.md$") ~= nil
end

function M.context()
  local path = vim.env.COTABBY_OPENCODE_CONTEXT
  if not path or path == "" then
    return nil
  end
  if not is_opencode_prompt_buffer() then
    return nil
  end

  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok or not lines or #lines == 0 then
    return nil
  end
  local decoded_ok, data = pcall(vim.json.decode, table.concat(lines, "\n"))
  if not decoded_ok or type(data) ~= "table" then
    return nil
  end

  local text = data.extraContext
  if type(text) ~= "string" or text == "" then
    return nil
  end
  -- Ignore a context file OpenCode did not refresh in the last ten minutes (e.g. after a crash).
  if type(data.updatedAt) == "number"
    and os.time() - math.floor(data.updatedAt / 1000) > STALE_SECONDS then
    return nil
  end
  return text
end

return M

-- Inline ghost rendering with extmarks.
--
-- Cotabby owns generation; Neovim owns the pixels. Rendering the continuation as `virt_text`
-- keeps it purely visual (it never enters the buffer, undo history, or `changedtick`), which is
-- exactly what the accept flow needs: Cotabby sends `accept` and only then do we write bytes.
--
-- Scope note: only the first line of a multi-line suggestion is painted inline. Insert mode rarely
-- wants a multi-row ghost in a terminal, and the full text is still inserted on accept. This keeps
-- the display honest instead of faking wrapped rows.
local M = {}

local namespace = vim.api.nvim_create_namespace("cotabby_bridge_ghost")

local function first_line(text)
  local line = text:match("^[^\n]*") or ""
  return line
end

-- Shows `text` as an inline ghost at the cursor of the current window.
function M.show(bufnr, text, highlight)
  M.clear(bufnr)
  if not text or text == "" then
    return
  end
  local line = first_line(text)
  if line == "" then
    return
  end

  local win = vim.api.nvim_get_current_win()
  local row, col = unpack(vim.api.nvim_win_get_cursor(win))
  if row < 1 then
    return
  end

  vim.api.nvim_buf_set_extmark(bufnr, namespace, row - 1, col, {
    virt_text = { { line, highlight or "Comment" } },
    virt_text_pos = "inline",
    hl_mode = "combine",
    priority = 100,
  })
end

function M.clear(bufnr)
  if not bufnr or bufnr == 0 then
    bufnr = vim.api.nvim_get_current_buf()
  end
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, namespace, 0, -1)
  end
end

return M

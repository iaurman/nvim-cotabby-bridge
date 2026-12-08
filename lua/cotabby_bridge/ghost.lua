-- Inline ghost rendering with extmarks, plus a bottom-right fallback for mid-line carets.
--
-- Cotabby owns generation; Neovim owns the pixels. Rendering the continuation as `virt_text`
-- keeps it purely visual (it never enters the buffer, undo history, or `changedtick`), which is
-- exactly what the accept flow needs: Cotabby sends `accept` and only then do we write bytes.
--
-- Placement is automatic:
--   * caret at the end of its line  -> inline `virt_text` after the cursor (a continuation),
--   * caret in the middle of a line -> a small floating window in the bottom-right corner.
-- An inline ghost in the middle of a line pushes the real text aside and reads as if it had
-- already been inserted, which is why that case uses the float instead.
--
-- Scope note: only the first line of a multi-line suggestion is painted. Insert mode rarely
-- wants a multi-row ghost in a terminal, and the full text is still inserted on accept. This
-- keeps the display honest instead of faking wrapped rows.
local M = {}

local namespace = vim.api.nvim_create_namespace("cotabby_bridge_ghost")

-- The floating window and its scratch buffer, when a mid-line suggestion is visible.
local float_win = nil
local float_buf = nil

local function first_line(text)
  return text:match("^[^\n]*") or ""
end

-- True when the caret has no visible text after it on its line, so an inline continuation is the
-- honest rendering. `bufnr` defaults to the current buffer.
function M.inline(bufnr)
  if not bufnr or bufnr == 0 then
    bufnr = vim.api.nvim_get_current_buf()
  end
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  local win = vim.api.nvim_get_current_win()
  local row, col = unpack(vim.api.nvim_win_get_cursor(win))
  local line = vim.api.nvim_buf_get_lines(bufnr, row - 1, row, false)[1]
  if not line then
    return true
  end
  -- `col` is a 0-based byte offset, so Lua's 1-based `sub` starts the tail at `col + 1`.
  local tail = line:sub(col + 1)
  return tail:match("%S") == nil
end

local function close_float()
  if float_win and vim.api.nvim_win_is_valid(float_win) then
    pcall(vim.api.nvim_win_close, float_win, true)
  end
  float_win = nil
  if float_buf and vim.api.nvim_buf_is_valid(float_buf) then
    pcall(vim.api.nvim_buf_delete, float_buf, { force = true })
  end
  float_buf = nil
end

-- Paints `text` in a one-row float anchored to the window's bottom-right corner, just above the
-- status line. Non-focusable on purpose: typing must never be redirected into the ghost.
local function show_float(win, text, highlight)
  close_float()
  local width = vim.api.nvim_win_get_width(win)
  local height = vim.api.nvim_win_get_height(win)

  local display = text
  -- Leave room for the frame's own edges. Truncate by characters, not bytes, so a multibyte
  -- suggestion is never cut mid-codepoint.
  local limit = math.max(4, width - 2)
  if vim.fn.strdisplaywidth(display) > limit then
    display = vim.fn.strcharpart(display, 0, limit - 1) .. "…"
  end

  local float_width = math.max(3, vim.fn.strdisplaywidth(display) + 2)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { display })
  local ok, fwin = pcall(vim.api.nvim_open_win, buf, false, {
    relative = "win",
    win = win,
    row = math.max(0, height - 1),
    col = math.max(0, width - 1),
    anchor = "SE",
    width = float_width,
    height = 1,
    style = "minimal",
    border = "none",
    focusable = false,
    noautocmd = true,
  })
  if not ok then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
    return
  end
  float_buf, float_win = buf, fwin
  vim.api.nvim_buf_set_extmark(buf, namespace, 0, 0, {
    end_col = #display,
    hl_group = highlight or "Comment",
  })
end

-- Shows `text` for the current caret: inline at the cursor when the caret is at the end of its
-- line, in the bottom-right corner when it is in the middle of the line.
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
  local row = vim.api.nvim_win_get_cursor(win)[1]
  if row < 1 then
    return
  end

  if not M.inline(bufnr) then
    show_float(win, line, highlight)
    return
  end

  local col = vim.api.nvim_win_get_cursor(win)[2]
  vim.api.nvim_buf_set_extmark(bufnr, namespace, row - 1, col, {
    virt_text = { { line, highlight or "Comment" } },
    virt_text_pos = "inline",
    hl_mode = "combine",
    priority = 100,
  })
end

function M.clear(bufnr)
  close_float()
  if not bufnr or bufnr == 0 then
    bufnr = vim.api.nvim_get_current_buf()
  end
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, namespace, 0, -1)
  end
end

return M

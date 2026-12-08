# nvim-cotabby-bridge

Neovim front-end for [Cotabby](https://github.com/iaurman/cotabby), the macOS inline-autocomplete
app.

Cotabby drives the models and decides **when** a completion is applied. The plugin reports the
buffer context, paints the ghost as virtual text, and inserts the accepted bytes. It registers **no
keymaps**, so it composes with `nvim-cmp` / `LuaSnip` instead of competing with them.

See the [external-editor bridge reference](https://github.com/iaurman/cotabby/blob/main/EXTERNAL_EDITOR_BRIDGE.md)
for the full wire protocol.

## Requirements

- macOS with Cotabby running a build that includes the external-editor bridge (the
  [`iaurman/cotabby`](https://github.com/iaurman/cotabby) fork until it lands upstream).
- Neovim 0.10+ (uses `vim.uv` and inline `virt_text`).

## Install

With `lazy.nvim`, add the repository:

```lua
{
  "iaurman/nvim-cotabby-bridge",
  name = "cotabby_bridge",
  -- The bridge starts automatically with sensible defaults.
  -- Add options here only if you need to change them:
  -- opts = { debounce_ms = 50, ghost_hl = "Comment" },
}
```

From a local clone (useful for development):

```bash
git clone https://github.com/iaurman/nvim-cotabby-bridge ~/plugins/nvim-cotabby-bridge
```

```lua
{
  dir = vim.fn.expand("~/plugins/nvim-cotabby-bridge"),
  name = "cotabby_bridge",
  lazy = false,
}
```

The plugin autostarts. To disable autostart and configure manually:

```lua
vim.g.cotabby_bridge_autostart = false
require("cotabby_bridge").setup({
  debounce_ms = 50,
})
```

## How completion is triggered

1. You type in insert mode. On each debounced `TextChangedI`, the plugin sends the bounded
   prefix/suffix, filetype, and path to Cotabby over a Unix domain socket.
2. Cotabby generates (through the same engines/settings as its normal autocomplete) and pushes a
   `suggestion`.
3. The plugin paints it:
   - as inline virtual text after the caret when the caret is at the end of its line, or
   - as a small floating window in the **bottom-right corner** when the caret is in the middle of
     a line (an inline ghost there would push the real text aside).
4. When you press your Cotabby accept key (Tab by default, or whatever you configured in Cotabby),
   Cotabby swallows the key and sends `accept`. The plugin inserts the text. Repeated Tab advances
   word by word.
5. If you leave insert mode or switch windows, the ghost clears and Cotabby is told to dismiss.

No keymap is installed, so if no Cotabby ghost is live, Tab behaves exactly as before (including
your `nvim-cmp` confirm mapping).

## Placement

The placement is automatic — there is nothing to configure:

| Caret | Rendering |
| --- | --- |
| End of the line (only whitespace after it) | inline virtual text after the cursor |
| Middle of the line (text after it) | one-row float in the bottom-right corner |

The float is non-focusable, so typing always stays in the buffer. It shows the first line of a
multi-line suggestion; accepting still inserts the full text.

## Commands

| Command | Meaning |
| --- | --- |
| `:CotabbyBridge status` | Show connection/sequence/suggestion state |
| `:CotabbyBridge start` | Connect now |
| `:CotabbyBridge stop` | Disconnect and clear the ghost |
| `:CotabbyBridge restart` | Re-read discovery and reconnect |
| `:CotabbyBridge accept` | Manually apply the current ghost (optional) |

## Options

```lua
require("cotabby_bridge").setup({
  enabled = true,
  -- Written by Cotabby on launch; contains { socket, protocol }.
  discovery_path = vim.fn.expand("~/Library/Application Support/Cotabby/bridge.json"),
  -- Fallback used when the discovery file is absent.
  socket_path = vim.fn.expand("~/Library/Application Support/Cotabby/bridge.sock"),
  debounce_ms = 50,
  max_prefix_chars = 14000,
  max_suffix_chars = 2000,
  ghost_hl = "Comment",
  filetypes = nil, -- nil = all
  excluded_filetypes = { "TelescopePrompt", "NvimTree", "neo-tree", "oil", "gitcommit" },
})
```

## OpenCode external editor

When [OpenCode](https://opencode.ai) opens its prompt in nvim (`<leader>e` by default), this plugin
automatically attaches the OpenCode conversation to the bridge request as `extraContext`, so
completions in the external editor know what you and the agent just discussed. The
[`opencode-cotabby-bridge`](https://github.com/iaurman/opencode-cotabby-bridge) TUI plugin provides
the other side of that hand-off.

It only does this when:

- `COTABBY_OPENCODE_CONTEXT` is set (inherited from the OpenCode TUI), and
- the buffer is OpenCode's `$TMPDIR/<digits>.md` prompt file.

A normal nvim session is unaffected. The hand-off file is mode `0600`, cleared when the OpenCode
plugin unloads, and ignored after 10 minutes.

## Troubleshooting

- **Nothing connects**: Cotabby must be running. It binds
  `~/Library/Application Support/Cotabby/bridge.sock` and writes `bridge.json` next to it on
  launch. Run `:CotabbyBridge status`.
- **Ghost appears but Tab does nothing**: Cotabby needs Accessibility permission (it owns the
  global accept tap). Check Cotabby's permissions.
- **Tab inserts a literal tab**: no ghost was live, so Cotabby deliberately did not consume Tab.
- **Stale ghost after switching apps**: the plugin clears on `InsertLeave`/`BufLeave`/`CursorMovedI`;
  Cotabby also clears on focus change.
- **Tab confirms the wrong thing while both Cotabby and `nvim-cmp` are open**: Cotabby's global
  accept tap runs before Neovim sees the key. Cotabby honors per-app shortcuts, so set a different
  accept key for `org.alacritty` in Cotabby's settings if you want `nvim-cmp` to keep Tab.

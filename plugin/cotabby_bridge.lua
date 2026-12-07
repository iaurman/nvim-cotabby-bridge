-- Plugin entry point. Loads once and wires commands.
--
-- Autostart:
--   `plugin/` scripts run when the plugin enters the runtimepath. Starting here makes the bridge
--   work with zero configuration. If you need custom options before the first connect, set
--   `vim.g.cotabby_bridge_autostart = false` and call `require("cotabby_bridge").setup({...})`.
if vim.g.loaded_cotabby_bridge then
  return
end
vim.g.loaded_cotabby_bridge = true

local ok, bridge = pcall(require, "cotabby_bridge")
if not ok then
  return
end

vim.api.nvim_create_user_command("CotabbyBridge", function(args)
  local action = args.args ~= "" and args.args or "status"
  if action == "start" then
    bridge.start()
    vim.notify("[cotabby] bridge start requested", vim.log.levels.INFO)
  elseif action == "stop" then
    bridge.stop()
    vim.notify("[cotabby] bridge stopped", vim.log.levels.INFO)
  elseif action == "restart" then
    bridge.stop()
    vim.defer_fn(function()
      bridge.start()
    end, 100)
    vim.notify("[cotabby] bridge restarting", vim.log.levels.INFO)
  elseif action == "accept" then
    if not bridge.accept() then
      vim.notify("[cotabby] no suggestion to accept", vim.log.levels.INFO)
    end
  elseif action == "status" then
    local status = bridge.status()
    vim.notify(
      string.format(
        "[cotabby] running=%s sequence=%d suggestion=%s",
        tostring(status.running),
        status.sequence,
        tostring(status.has_suggestion)
      ),
      vim.log.levels.INFO
    )
  else
    vim.notify("[cotabby] usage: :CotabbyBridge [start|stop|restart|status|accept]", vim.log.levels.WARN)
  end
end, {
  nargs = "?",
  complete = function()
    return { "start", "stop", "restart", "status", "accept" }
  end,
  desc = "Control the Cotabby completion bridge",
})

if vim.g.cotabby_bridge_autostart ~= false then
  bridge.setup()
end

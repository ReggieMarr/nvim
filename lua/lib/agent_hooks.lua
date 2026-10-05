-- lua/lib/agent_hooks.lua
-- Entry point for Claude Code hook events forwarded by
-- ~/.claude/hooks/nvim-bridge.sh via `nvim --server $NVIM --remote-expr`.

local M = {}

local levels = vim.log.levels

local function in_terminal() return vim.bo.buftype == 'terminal' end

local handlers = {
  PostToolUse = function() vim.cmd 'silent! checktime' end,

  Stop = function()
    vim.cmd 'silent! checktime'
    if not in_terminal() then vim.notify('Finished', levels.INFO) end
  end,

  Notification = function(ev)
    if not in_terminal() then vim.notify(ev.message or 'Notification', levels.WARN) end
  end,
}

--- Dispatch a hook payload; always returns '' (the remote-expr result).
---@param json string  {hook_event_name, message?, tool_name?, file?}
---@return string
function M.handle(json)
  vim.schedule(function()
    local ok, ev = pcall(vim.json.decode, json, { luanil = { object = true, array = true } })
    if not ok or type(ev) ~= 'table' then return end
    local fn = handlers[ev.hook_event_name]
    if fn then fn(ev) end
  end)
  return ''
end

return M

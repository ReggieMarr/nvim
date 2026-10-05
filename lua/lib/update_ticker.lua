-- lua/lib/update_ticker.lua
-- Statusline segment for pending lazy.nvim updates: a short marquee instead of
-- lazy's startup notification.  The timer only runs while updates are pending.

local M = {}

local WIDTH = 30 -- cells shown at once
local STEP_MS = 350
local GAP = '   '

local offset = 0
local timer

---@return string[]
local function pending()
  local ok, checker = pcall(require, 'lazy.manage.checker')
  return ok and checker.updated or {}
end

---@param names string[]
---@return string
function M.text(names)
  names = names or pending()
  if #names == 0 then return '' end
  return string.format('󰚰 %d update%s: %s', #names, #names == 1 and '' or 's', table.concat(names, ' · '))
end

--- A WIDTH-cell window onto `text`, advanced by `step` characters.  Text that
--- already fits is returned unscrolled.
---@param text string
---@param width integer
---@param step integer
---@return string
function M.frame(text, width, step)
  local chars = vim.fn.split(text, '\\zs')
  if #chars <= width then return text end
  local loop = vim.list_extend(vim.fn.split(text .. GAP, '\\zs'), {})
  local n = #loop
  local out = {}
  for i = 0, width - 1 do out[#out + 1] = loop[(step + i) % n + 1] end
  return table.concat(out)
end

local function stop()
  if timer then
    timer:stop()
    timer:close()
    timer = nil
  end
  offset = 0
end

local function start()
  if timer then return end
  timer = assert(vim.uv.new_timer())
  timer:start(STEP_MS, STEP_MS, vim.schedule_wrap(function()
    if #pending() == 0 then return stop() end
    offset = offset + 1
    vim.cmd.redrawstatus()
  end))
end

--- lualine component body.
---@return string
function M.component()
  local text = M.text()
  if text == '' then
    stop()
    return ''
  end
  start()
  return M.frame(text, WIDTH, offset)
end

function M.active() return #pending() > 0 end

return M

-- lua/lib/splash.lua
-- Startup splash: a centered image (vim.ui.img, kitty graphics) over a
-- tagline, in a scratch buffer.  Falls back to the tagline alone when the
-- terminal cannot display images.

local M = {}

local TAGLINE = 'Everything is mutable.'
local CELL_ASPECT = 0.5 -- terminal cell width / height
local MARGIN_ROWS = 8 -- rows kept free around the image block
local MAX_IMG_ROWS = 28
local RESIZE_DEBOUNCE_MS = 120
local WIN_OPTS = {
  number = false, relativenumber = false, signcolumn = 'no', foldcolumn = '0',
  statuscolumn = '', cursorline = false, colorcolumn = '', list = false, spell = false,
  wrap = false,
}

local state = {}

--- PNG pixel size from the IHDR chunk.
---@param data string
---@return number width, number height
local function png_size(data)
  local function u32(i)
    local a, b, c, d = data:byte(i, i + 3)
    return ((a * 256 + b) * 256 + c) * 256 + d
  end
  return u32(17), u32(21)
end

--- Block layout for a window of rows x cols.  Rows and columns are 1-indexed
--- window-relative; `top` is the number of blank lines above the image.
---@param rows integer
---@param cols integer
---@param ratio number  image width / height in pixels
---@return table
function M.layout(rows, cols, ratio)
  local img_h = math.max(4, math.min(MAX_IMG_ROWS, rows - MARGIN_ROWS))
  local img_w = math.floor(img_h * ratio / CELL_ASPECT + 0.5)
  if img_w > cols - 2 then
    img_w = math.max(2, cols - 2)
    img_h = math.max(2, math.floor(img_w * CELL_ASPECT / ratio))
  end
  local top = math.max(0, math.floor((rows - (img_h + 2)) / 2))
  return {
    top = top,
    img_h = img_h,
    img_w = img_w,
    img_row = top + 1,
    img_col = math.max(1, math.floor((cols - img_w) / 2) + 1),
    tagline_col = math.max(0, math.floor((cols - vim.fn.strdisplaywidth(TAGLINE)) / 2)),
  }
end

local function hide_image()
  if state.img_id then
    vim.ui.img.del(state.img_id)
    state.img_id = nil
  end
end

local function win_valid() return state.win and vim.api.nvim_win_is_valid(state.win) end

local function render()
  if not (state.buf and vim.api.nvim_buf_is_valid(state.buf) and win_valid()) then return end
  local rows, cols = vim.api.nvim_win_get_height(state.win), vim.api.nvim_win_get_width(state.win)
  local l = M.layout(rows, cols, state.ratio or 1)
  state.layout = l

  local lines = {}
  for _ = 1, l.top + l.img_h + 1 do lines[#lines + 1] = '' end
  lines[#lines + 1] = string.rep(' ', l.tagline_col) .. TAGLINE
  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false
  -- Pin the view: a shrinking window scrolls to keep the cursor visible, and
  -- the image is placed assuming the buffer starts at the window's top row.
  vim.api.nvim_win_call(state.win, function()
    vim.fn.winrestview { topline = 1, leftcol = 0, lnum = #lines, col = l.tagline_col }
  end)
end

--- Show the image while the splash window has focus, hide it otherwise so
--- it never paints over floats or other buffers.
local function sync()
  if not state.data then return end
  local active = win_valid()
    and vim.api.nvim_get_current_win() == state.win
    and vim.api.nvim_win_get_buf(state.win) == state.buf
  if not active then return hide_image() end

  local l = state.layout
  local pos = vim.api.nvim_win_get_position(state.win)
  local opts = {
    row = pos[1] + l.img_row,
    col = pos[2] + l.img_col,
    width = l.img_w,
    height = l.img_h,
  }
  if state.img_id then
    vim.ui.img.set(state.img_id, opts)
  else
    state.img_id = vim.ui.img.set(state.data, opts)
  end
end

local function close()
  hide_image()
  if state.timer then
    state.timer:stop()
    state.timer:close()
  end
  if win_valid() then
    for k, v in pairs(state.saved_wo or {}) do vim.wo[state.win][k] = v end
  end
  pcall(vim.api.nvim_del_augroup_by_name, 'splash_live')
  state = {}
end

--- Open the splash in the current window.
---@param image? string  PNG path; nil or unreadable gives a text-only splash
function M.open(image)
  close()
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  state = { win = win, buf = buf, saved_wo = {} }

  local ok, supported = pcall(vim.ui.img._supported, { timeout = 300 })
  if image and vim.fn.filereadable(image) == 1 and ok and supported then
    state.data = vim.fn.readblob(image)
    local w, h = png_size(state.data)
    state.ratio = w / h
  end

  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = 'splash'
  for k, v in pairs(WIN_OPTS) do
    state.saved_wo[k] = vim.wo[win][k]
    vim.wo[win][k] = v
  end

  render()

  local group = vim.api.nvim_create_augroup('splash_live', { clear = true })
  vim.api.nvim_create_autocmd({ 'WinEnter', 'BufEnter', 'FocusGained' }, {
    group = group, callback = function() vim.schedule(sync) end,
  })
  -- The terminal can drop image data on resize, so rebuild rather than move.
  -- Debounced: fullscreen transitions emit several intermediate sizes.
  local timer = assert(vim.uv.new_timer())
  state.timer = timer
  vim.api.nvim_create_autocmd({ 'VimResized', 'WinResized' }, {
    group = group,
    callback = function()
      timer:stop()
      timer:start(RESIZE_DEBOUNCE_MS, 0, vim.schedule_wrap(function()
        hide_image()
        render()
        sync()
      end))
    end,
  })
  vim.api.nvim_create_autocmd({ 'BufWinLeave', 'BufWipeout' }, {
    group = group, buffer = buf, once = true, callback = close,
  })
  sync()
end

--- Open the splash when started bare: no file args, no stdin, empty buffer.
---@param image string
function M.maybe_open(image)
  local buf = vim.api.nvim_get_current_buf()
  local bare = vim.fn.argc() == 0
    and not vim.g.splash_stdin
    and vim.api.nvim_buf_get_name(buf) == ''
    and not vim.bo[buf].modified
    and vim.api.nvim_buf_line_count(buf) == 1
    and vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ''
  if bare and #vim.api.nvim_list_uis() > 0 then M.open(image) end
end

return M

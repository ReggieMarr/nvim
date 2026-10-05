-- tests/spec/splash_spec.lua
-- Unit tests for lib/splash.lua — layout math and image lifecycle
-- (vim.ui.img is stubbed; no terminal is involved).

local pass, fail = 0, 0

local function it(name, fn)
  local ok, err = pcall(fn)
  if ok then
    pass = pass + 1
    io.write('  \27[32m✓\27[0m ' .. name .. '\n')
  else
    fail = fail + 1
    io.write('  \27[31m✗ FAIL\27[0m ' .. name .. '\n')
    io.write('    ' .. tostring(err) .. '\n')
  end
end

local function eq(a, b, label)
  local msg = label and (label .. ': ') or ''
  assert(a == b, msg .. string.format('expected %s, got %s', vim.inspect(b), vim.inspect(a)))
end

print '\n=== lib/splash ==='

local splash = require 'lib.splash'
local image = vim.fs.joinpath(vim.fn.stdpath 'config', 'assets', 'cavorite_x7.png')

it('asset exists and is a PNG', function()
  local data = vim.fn.readblob(image)
  eq(data:sub(2, 4), 'PNG')
end)

it('layout keeps the block inside the window', function()
  for _, size in ipairs { { 50, 200 }, { 24, 80 }, { 12, 40 }, { 60, 30 } } do
    local rows, cols = size[1], size[2]
    local l = splash.layout(rows, cols, 600 / 776)
    assert(l.img_row >= 1 and l.img_row + l.img_h - 1 <= rows, 'rows overflow at ' .. rows)
    assert(l.img_col >= 1 and l.img_col + l.img_w - 1 <= cols, 'cols overflow at ' .. cols)
  end
end)

it('layout centers horizontally and preserves aspect', function()
  local l = splash.layout(40, 100, 0.5)
  eq(l.img_col, math.floor((100 - l.img_w) / 2) + 1)
  assert(math.abs(l.img_w * 0.5 / l.img_h - 0.5) < 0.1, 'aspect drift')
end)

local calls, next_id
local function stub_img()
  calls, next_id = {}, 100
  vim.ui.img = {
    _supported = function() return true end,
    set = function(a, opts)
      if type(a) == 'string' then
        next_id = next_id + 1
        table.insert(calls, { 'new', next_id, opts })
        return next_id
      end
      table.insert(calls, { 'move', a, opts })
      return a
    end,
    del = function(id) table.insert(calls, { 'del', id }); return true end,
  }
end

it('open places the image and writes the tagline', function()
  stub_img()
  vim.cmd 'enew'
  splash.open(image)
  eq(calls[1][1], 'new')
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  assert(lines[#lines]:find('Everything is mutable.', 1, true), 'tagline missing')
  eq(vim.bo.filetype, 'splash')
end)

it('leaving the splash window hides the image', function()
  stub_img()
  vim.cmd 'enew'
  splash.open(image)
  vim.cmd 'vnew'
  vim.wait(50, function() return false end)
  eq(calls[#calls][1], 'del')
end)

it('wiping the splash buffer deletes the image', function()
  stub_img()
  vim.cmd 'enew'
  splash.open(image)
  vim.cmd 'bwipeout!'
  eq(calls[#calls][1], 'del')
end)

it('resize rebuilds the image once after the debounce', function()
  stub_img()
  vim.cmd 'enew'
  splash.open(image)
  vim.wait(50, function() return false end)
  calls = {}
  for _ = 1, 3 do vim.api.nvim_exec_autocmds('VimResized', {}) end
  vim.wait(400, function() return #calls >= 2 end)
  eq(#calls, 2)
  eq(calls[1][1], 'del')
  eq(calls[2][1], 'new')
end)

it('resize re-pins a scrolled view to the top of the buffer', function()
  stub_img()
  vim.cmd 'enew'
  splash.open(image)
  vim.api.nvim_win_call(0, function() vim.fn.winrestview { topline = 10 } end)
  vim.api.nvim_exec_autocmds('VimResized', {})
  vim.wait(400, function() return vim.fn.line 'w0' == 1 end)
  eq(vim.fn.line 'w0', 1)
end)

it('unsupported terminal gives a text-only splash', function()
  stub_img()
  vim.ui.img._supported = function() return false end
  vim.cmd 'enew'
  splash.open(image)
  for _, c in ipairs(calls) do assert(c[1] ~= 'new', 'image placed on unsupported terminal') end
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  assert(lines[#lines]:find('mutable', 1, true), 'tagline missing')
end)

print(string.format('\n  %d passed, %d failed', pass, fail))
if fail > 0 then vim.cmd 'cquit 1' end

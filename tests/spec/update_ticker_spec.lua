-- tests/spec/update_ticker_spec.lua
-- Unit tests for lib/update_ticker.lua — pending-update marquee.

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

local function eq(a, b)
  assert(a == b, string.format('expected %s, got %s', vim.inspect(b), vim.inspect(a)))
end

print '\n=== lib/update_ticker ==='

local ticker = require 'lib.update_ticker'

it('no pending updates gives empty text', function()
  eq(ticker.text {}, '')
end)

it('text counts and pluralises', function()
  assert(ticker.text({ 'a' }):find('1 update: a', 1, true))
  assert(ticker.text({ 'a', 'b' }):find('2 updates: a · b', 1, true))
end)

it('short text is not scrolled', function()
  eq(ticker.frame('hello', 30, 7), 'hello')
end)

it('long text is a fixed-width window that wraps', function()
  local text = string.rep('abcdefghij', 5) -- 50 chars
  for step = 0, 60 do
    eq(vim.fn.strchars(ticker.frame(text, 30, step)), 30)
  end
  eq(ticker.frame(text, 30, 0), text:sub(1, 30))
  eq(ticker.frame(text, 30, 1), text:sub(2, 31))
end)

it('multibyte glyphs are not split', function()
  local frame = ticker.frame('󰚰 ' .. string.rep('é', 40), 30, 3)
  eq(vim.fn.strchars(frame), 30)
  assert(vim.fn.json_encode(frame), 'valid utf-8')
end)

it('component reads lazy checker state and reports activity', function()
  package.loaded['lazy.manage.checker'] = { updated = { 'x', 'y' } }
  assert(ticker.active())
  assert(ticker.component():find('2 updates', 1, true))
  package.loaded['lazy.manage.checker'] = { updated = {} }
  assert(not ticker.active())
  eq(ticker.component(), '')
end)

print(string.format('\n  %d passed, %d failed', pass, fail))
if fail > 0 then vim.cmd 'cquit 1' end

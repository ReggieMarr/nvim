-- tests/spec/agent_hooks_spec.lua
-- Unit tests for lib/agent_hooks.lua — Claude Code hook dispatch.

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

print '\n=== lib/agent_hooks ==='

local hooks = require 'lib.agent_hooks'

local notes
local function capture(json)
  notes = {}
  local orig = vim.notify
  vim.notify = function(msg, level) table.insert(notes, { msg = msg, level = level }) end
  local ret = hooks.handle(json)
  vim.wait(100, function() return false end)
  vim.notify = orig
  return ret
end

it('returns empty string synchronously', function()
  eq(capture '{"hook_event_name":"PostToolUse"}', '')
  eq(#notes, 0)
end)

it('Stop notifies Finished outside a terminal', function()
  capture '{"hook_event_name":"Stop"}'
  eq(#notes, 1)
  eq(notes[1].msg, 'Finished')
end)

it('Notification notifies at WARN with the message', function()
  capture '{"hook_event_name":"Notification","message":"needs input"}'
  eq(#notes, 1)
  eq(notes[1].msg, 'needs input')
  eq(notes[1].level, vim.log.levels.WARN)
end)

it('Notification with null message does not error', function()
  capture '{"hook_event_name":"Notification","message":null}'
  eq(#notes, 1)
end)

it('is silent inside a terminal buffer', function()
  vim.cmd 'enew'
  vim.fn.termopen { 'true' }
  capture '{"hook_event_name":"Stop"}'
  capture '{"hook_event_name":"Notification","message":"x"}'
  eq(#notes, 0)
  vim.cmd 'bwipeout!'
end)

it('ignores malformed json and unknown events', function()
  capture 'not json'
  capture '{"hook_event_name":"Bogus"}'
  eq(#notes, 0)
end)

print(string.format('\n  %d passed, %d failed', pass, fail))
if fail > 0 then vim.cmd 'cquit 1' end

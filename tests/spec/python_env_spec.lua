-- tests/spec/python_env_spec.lua
-- Unit tests for lib/python_env.lua — the shared project/interpreter
-- resolver used by both the Python LSP servers (python.lua) and the
-- debugger (debugging.lua).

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

print '\n=== lib/python_env ==='

local python_env = require 'lib.python_env'

-- ── Fixture tree ─────────────────────────────────────────────────────────
-- <tmp>/repo/                            (.git, no pyproject.toml anywhere)
-- <tmp>/repo/tools/x7-forge/implementation/x7-tools/pyproject.toml + .venv/bin/python
-- <tmp>/repo/tools/analysis/explore_replay.py     (no ancestor project marker)
-- <tmp>/repo/own_project/pyproject.toml + own_project/.venv/bin/python
-- <tmp>/repo/own_project/sub/script.py            (ancestor project marker exists)

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, 'p')

local function write(path, content)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  local fh = assert(io.open(path, 'w'))
  fh:write(content or '')
  fh:close()
end

local repo = tmp .. '/repo'
write(repo .. '/.git/HEAD', 'ref: refs/heads/main\n')

local x7_tools = repo .. '/tools/x7-forge/implementation/x7-tools'
write(x7_tools .. '/pyproject.toml', '[project]\nname = "x7-tools"\n')
write(x7_tools .. '/.venv/bin/python', '#!/bin/sh\n')

local analysis_file = repo .. '/tools/analysis/explore_replay.py'
write(analysis_file, '# analysis script, no project markers of its own\n')

local own_project = repo .. '/own_project'
write(own_project .. '/pyproject.toml', '[project]\nname = "own-project"\n')
write(own_project .. '/.venv/bin/python', '#!/bin/sh\n')

local own_project_file = own_project .. '/sub/script.py'
write(own_project_file, '# lives under its own project\n')

local orphan_file = tmp .. '/no_repo_at_all/script.py'
write(orphan_file, '# not under any git repo or project marker\n')

-- ── find_project_root ───────────────────────────────────────────────────

it('find_project_root finds an ancestor pyproject.toml directly', function()
  eq(python_env.find_project_root(own_project_file), own_project)
end)

it('find_project_root falls back to the vendored x7-tools project', function()
  eq(python_env.find_project_root(analysis_file), x7_tools)
end)

it('find_project_root returns nil with no ancestor marker and no x7-forge submodule', function()
  eq(python_env.find_project_root(orphan_file), nil)
end)

-- ── python_for_root / find_python ───────────────────────────────────────

it('python_for_root resolves the project .venv', function()
  eq(python_env.python_for_root(own_project), own_project .. '/.venv/bin/python')
end)

it('find_python resolves tools/analysis files to the x7-tools venv', function()
  eq(python_env.find_python(analysis_file), x7_tools .. '/.venv/bin/python')
end)

it('find_python resolves a file under its own project to that project\'s venv', function()
  eq(python_env.find_python(own_project_file), own_project .. '/.venv/bin/python')
end)

it('find_python falls back to python3 when no project root exists', function()
  eq(python_env.find_python(orphan_file), 'python3')
end)

-- ── pyrightconfig.json as the project root ─────────────────────────────
-- A repo that declares its Python environment in pyrightconfig.json (as pyright
-- itself does) must have that directory chosen as the root: basedpyright only
-- reads venvPath/venv/extraPaths from the file when it sits at the workspace
-- root, so a resolver that skips it silently drops extraPaths for the repo.

local pr = tmp .. '/pyright_repo'
write(pr .. '/.git/HEAD', 'ref: refs/heads/main\n')
local pr_x7 = pr .. '/tools/x7-forge/implementation/x7-tools'
write(pr_x7 .. '/pyproject.toml', '[project]\nname = "x7-tools"\n')
write(pr_x7 .. '/.venv/bin/python', '#!/bin/sh\n')
write(pr_x7 .. '/x7_tools/cli.py', '')
write(pr .. '/pyrightconfig.json', vim.json.encode {
  venvPath = 'tools/x7-forge/implementation/x7-tools',
  venv = '.venv',
  extraPaths = { 'tools/tasks' },
})
local pr_file = pr .. '/verification/test_thing.py'
write(pr_file, '')

it('find_project_root picks the directory holding pyrightconfig.json', function()
  eq(python_env.find_project_root(pr_file), pr)
end)

it('a nearer pyproject.toml still wins over an outer pyrightconfig.json', function()
  eq(python_env.find_project_root(pr_x7 .. '/x7_tools/cli.py'), pr_x7)
end)

it('python_for_root reads venvPath and venv from pyrightconfig.json', function()
  eq(python_env.python_for_root(pr), pr_x7 .. '/.venv/bin/python')
end)

it('find_python resolves a pyrightconfig repo file to the configured venv', function()
  eq(python_env.find_python(pr_file), pr_x7 .. '/.venv/bin/python')
end)

it('an absolute venvPath is honoured', function()
  local abs = tmp .. '/abs_repo'
  write(abs .. '/pyrightconfig.json', vim.json.encode { venvPath = pr_x7, venv = '.venv' })
  eq(python_env.python_for_root(abs), pr_x7 .. '/.venv/bin/python')
end)

it('a pyrightconfig.json naming a missing venv falls back to the root .venv', function()
  local r = tmp .. '/missing_venv_repo'
  write(r .. '/pyrightconfig.json', vim.json.encode { venvPath = '.', venv = '.nope' })
  write(r .. '/.venv/bin/python', '#!/bin/sh\n')
  eq(python_env.python_for_root(r), r .. '/.venv/bin/python')
end)

it('an unparseable pyrightconfig.json is ignored, not an error', function()
  local r = tmp .. '/bad_json_repo'
  write(r .. '/pyrightconfig.json', '{ not json at all')
  write(r .. '/.venv/bin/python', '#!/bin/sh\n')
  eq(python_env.python_for_root(r), r .. '/.venv/bin/python')
end)

-- ── Cleanup ──────────────────────────────────────────────────────────────
vim.fn.delete(tmp, 'rf')

-- Summary
io.write(string.format('\n  %d passed, %d failed\n', pass, fail))
if fail > 0 then vim.cmd 'cq 1' end

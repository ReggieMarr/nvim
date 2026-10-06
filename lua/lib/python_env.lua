-- lua/lib/python_env.lua
-- Resolves which Python project (and interpreter) owns a given file.
--
-- The LSP (basedpyright/ruff, for import resolution + formatting) and the
-- debugger (debugpy, for actually running the code) all need to agree on
-- the same project root and interpreter, or some subset silently doesn't
-- work while the rest does. This is the one place all three call into, so
-- a fix here can't drift into three independent copies of the same walk.
--
-- x7-forge repos (system-68_flight-controls and siblings) put real Python
-- dependencies (pandas, plotly, pyarrow, ...) on x7-tools's own uv project
-- at tools/x7-forge/implementation/x7-tools, not on the outer repo — which
-- usually has no pyproject.toml/.venv of its own at all. A file like
-- tools/analysis/explore_replay.py that's meant to feed an x7-tools task
-- has no ancestor project marker to find, so it falls back to x7-tools's
-- project root below.

local M = {}

local PROJECT_MARKERS = {
  -- Pyright's own definition of a project root: basedpyright only reads
  -- venvPath/venv/extraPaths from this file when it sits at the workspace
  -- root, so a resolver that skips it can pick a root that hides the file.
  'pyrightconfig.json',
  'uv.lock',
  'pyproject.toml',
  'ruff.toml',
  '.ruff.toml',
  '.python-version',
  'setup.cfg',
  'setup.py',
  'requirements.txt',
}

--- Nearest ancestor directory (from `path` upward) containing any file that
--- marks a Python project root.
---@param path string
---@return string? root
local function find_ancestor_project_root(path)
  local dir = vim.fs.dirname(path)
  local found = vim.fs.find(PROJECT_MARKERS, { path = dir, upward = true })[1]
  return found and vim.fs.dirname(found) or nil
end

--- Find the git root above `path`, if any.
---@param path string
---@return string? git_root
local function find_git_root(path)
  local dir = vim.fs.dirname(path)
  local found = vim.fs.find('.git', { path = dir, upward = true })[1]
  return found and vim.fs.dirname(found) or nil
end

--- x7-forge's bundled tooling project root, if this file lives under a repo
--- that vendors it as tools/x7-forge — the fallback project root for
--- scripts (e.g. tools/analysis/*.py) that feed an x7-tools task but have
--- no pyproject.toml of their own.
---@param path string
---@return string? root
local function find_x7_tools_root(path)
  local git_root = find_git_root(path)
  if not git_root then return nil end
  local root = git_root .. '/tools/x7-forge/implementation/x7-tools'
  return vim.uv.fs_stat(root) and root or nil
end

--- Ask `uv python find` for whatever interpreter a directory's
--- pyproject.toml/uv.lock resolves to.
---@param root string
---@return string? venv_python
local function find_uv_python(root)
  local result = vim.system({ 'uv', 'python', 'find' }, { cwd = root, text = true }):wait()
  if result.code ~= 0 or not result.stdout then return nil end
  local python_path = result.stdout:gsub('%s+$', '')
  local bin_dir = python_path:match '^(.+)/bin/python' or python_path:match '^(.+)/Scripts/python'
  if not bin_dir then return nil end
  local python = bin_dir .. '/python'
  return vim.uv.fs_stat(python) and python or nil
end

--- Resolve the Python project root that owns `path`: nearest ancestor
--- pyproject.toml/uv.lock/etc, else the repo's vendored x7-tools project,
--- else nil (caller decides the final fallback — e.g. '.git').
---@param path string
---@return string? root
function M.find_project_root(path)
  return find_ancestor_project_root(path) or find_x7_tools_root(path)
end

--- The interpreter named by `<root>/pyrightconfig.json` (`venvPath` + `venv`), if
--- the file exists and that interpreter does too. `venvPath` is relative to the
--- config file's own directory, as pyright resolves it. The repo declares its
--- environment there once; every pyright-based editor and the CLI honour it.
---@param root string
---@return string? venv_python
local function find_pyrightconfig_python(root)
  local path = root .. '/pyrightconfig.json'
  if not vim.uv.fs_stat(path) then return nil end
  local ok, cfg = pcall(vim.json.decode, table.concat(vim.fn.readfile(path), '\n'))
  if not ok or type(cfg) ~= 'table' or not cfg.venv then return nil end
  local venv_path = cfg.venvPath or '.'
  if not vim.startswith(venv_path, '/') then venv_path = root .. '/' .. venv_path end
  local python = vim.fs.normalize(venv_path .. '/' .. cfg.venv .. '/bin/python')
  return vim.uv.fs_stat(python) and python or nil
end

--- Resolve the Python interpreter for an already-known project root
--- (typically an LSP's resolved config.root_dir).
---@param root string
---@return string python_executable
function M.python_for_root(root)
  local configured = find_pyrightconfig_python(root)
  if configured then return configured end
  local venv = root .. '/.venv/bin/python'
  if vim.uv.fs_stat(venv) then return venv end
  return find_uv_python(root) or 'python3'
end

--- Resolve the Python interpreter that owns `path` directly, for callers
--- (e.g. the debugger) that don't already have an LSP-resolved root.
---@param path string absolute path to the file being run/debugged
---@return string python_executable
function M.find_python(path)
  local root = M.find_project_root(path)
  if not root then return 'python3' end
  return M.python_for_root(root)
end

return M

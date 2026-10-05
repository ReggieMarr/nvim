-- lua/modules/agents.lua
-- AI coding agent module: terminal-based integration for pi and claude code.
--
-- Provides persistent, togglable terminal sessions for each agent so you
-- can flip between your editor and an agent conversation without losing
-- state.  Agents are launched inside snacks.terminal which handles:
--   - auto-insert mode on focus
--   - window chrome (border, title)
--   - lifecycle (the terminal persists across toggles)
--
-- pi  uses personal tokens (already configured in the shell environment).
-- claude code uses the corporate Anthropic account.
--
-- Keybindings follow the Doom "SPC o" (open) convention:
--   SPC a a  — toggle last-used agent
--   SPC a p  — toggle pi
--   SPC a c  — toggle claude code
--   SPC a t  — toggle a plain terminal
--   SPC a s  — send @file#Lx-y reference of the visual selection (no submit)
--   SPC a S  — send reference + fenced selection via bracketed paste
--   SPC a f  — send @file reference of the current buffer
--   SPC a b  — add current buffer to Claude's context (claudecode.nvim)
--   SPC a y  — accept Claude's proposed diff (claudecode.nvim)
--   SPC a n  — reject Claude's proposed diff (claudecode.nvim)
--
-- claudecode.nvim runs the IDE-protocol server only (diffs, selection,
-- diagnostics); the terminal stays with snacks.terminal.  It auto-starts at
-- VeryLazy so terminals opened afterwards inherit its connection env.
--
-- Domain: agents

local env = require 'env'

return env.module.register {
  name = 'agents',
  domain = 'agents',
  depends_on = { 'interface' },
  optional_deps = {},

  plugins = {
    ['coder/claudecode.nvim'] = {
      dependencies = { 'folke/snacks.nvim' },
      event = 'VeryLazy',
      opts = {
        terminal = { provider = 'none' },
        diff_opts = { open_in_new_tab = true },
      },
    },
  },

  setup = function()
    local snacks = require 'snacks'

    -- Enable snacks.terminal now that we need it
    snacks.config.terminal = { enabled = true }

    -- ── Agent definitions ───────────────────────────────────────────
    -- Each agent is a table with:
    --   cmd       — shell command to launch
    --   cwd_fn    — function returning the working directory (default: project root or cwd)
    --   env       — optional extra environment variables (env_fn: computed per open)
    --   available — function returning whether the binary exists

    --- Resolve project root: workspace state > git root > cwd
    local function project_root()
      local root = env.state.get 'workspace.root'
      if root then return root end
      local git_root = vim.fn.systemlist('git rev-parse --show-toplevel')[1]
      if vim.v.shell_error == 0 and git_root and git_root ~= '' then return git_root end
      return vim.fn.getcwd()
    end

    --- IDE-protocol connection env for terminals claudecode.nvim does not own.
    local function claudecode_env()
      local ok, cc = pcall(require, 'claudecode')
      local port = ok and cc.state and cc.state.port
      if not port then return nil end
      return { ENABLE_IDE_INTEGRATION = 'true', CLAUDE_CODE_SSE_PORT = tostring(port) }
    end

    local agents = {
      pi = {
        cmd       = 'pi',
        cwd_fn    = project_root,
        available = function() return vim.fn.executable('pi') == 1 end,
      },
      claude = {
        cmd       = 'claude',
        cwd_fn    = project_root,
        env_fn    = claudecode_env,
        available = function() return vim.fn.executable('claude') == 1 end,
      },
      terminal = {
        cmd       = vim.o.shell,
        cwd_fn    = project_root,
        available = function() return true end,
      },
    }

    -- Track last-used agent for quick toggle
    local last_agent = nil

    -- ── Terminal cache ──────────────────────────────────────────────
    -- Snacks.terminal uses the cmd string as a key for persistence.
    -- Calling toggle() with the same cmd re-opens the existing session.

    --- Validate an agent name and availability.
    ---@param name string
    ---@return table? agent
    local function resolve_agent(name)
      local agent = agents[name]
      if not agent then
        vim.notify('agents: unknown agent "' .. name .. '"', vim.log.levels.ERROR)
        return nil
      end
      if not agent.available() then
        vim.notify(
          string.format('agents: "%s" is not installed (command: %s)', name, agent.cmd),
          vim.log.levels.ERROR
        )
        return nil
      end
      return agent
    end

    --- Terminal identity opts; snacks keys terminals on cmd + cwd + env.
    local function term_key(agent)
      return {
        cwd = agent.cwd_fn and agent.cwd_fn() or vim.fn.getcwd(),
        env = agent.env_fn and agent.env_fn() or agent.env,
      }
    end

    --- Open or toggle an agent terminal.
    ---@param name string  Key into the agents table
    local function toggle_agent(name)
      local agent = resolve_agent(name)
      if not agent then return end

      last_agent = name

      local opts = term_key(agent)
      opts.interactive = true
      opts.win = {
        position  = 'float',
        border    = 'rounded',
        title     = ' ' .. name .. ' ',
        title_pos = 'center',
        width     = 0.85,
        height    = 0.85,
      }
      snacks.terminal.toggle(agent.cmd, opts)
    end

    -- ── Send to agent ───────────────────────────────────────────────

    local OPEN_DELAY_MS = 1500
    local PASTE_START, PASTE_END = '\27[200~', '\27[201~'

    --- Deliver text to the agent terminal, opening it first if needed.
    ---@param text string
    local function send(text)
      local name = last_agent or 'pi'
      local agent = resolve_agent(name)
      if not agent then return end

      local function deliver(term)
        local chan = vim.bo[term.buf].channel
        if not chan or chan <= 0 then
          vim.notify('agents: ' .. name .. ' terminal has no live channel', vim.log.levels.WARN)
          return
        end
        vim.fn.chansend(chan, text)
        term:show():focus()
      end

      local key = term_key(agent)
      key.create = false
      local term = snacks.terminal.get(agent.cmd, key)
      if term then return deliver(term) end

      toggle_agent(name)
      vim.defer_fn(function()
        local opened = snacks.terminal.get(agent.cmd, key)
        if opened then
          deliver(opened)
        else
          vim.notify('agents: ' .. name .. ' terminal did not start', vim.log.levels.WARN)
        end
      end, OPEN_DELAY_MS)
    end

    --- `@relpath` for the current buffer, or nil with a warning.
    local function buffer_ref()
      local path = vim.api.nvim_buf_get_name(0)
      if path == '' then
        vim.notify('agents: buffer has no file', vim.log.levels.WARN)
        return nil
      end
      return '@' .. (vim.fs.relpath(project_root(), path) or path)
    end

    --- Reference (and optionally text) for the active visual selection.
    --- Must run while still in visual mode so 'v' and '.' are live.
    ---@param with_text boolean
    ---@return string? payload
    local function selection_payload(with_text)
      local ref = buffer_ref()
      if not ref then return nil end

      local vmode = vim.fn.mode()
      local l1, l2 = vim.fn.line 'v', vim.fn.line '.'
      if l1 > l2 then l1, l2 = l2, l1 end
      ref = ref .. (l1 == l2 and '#L' .. l1 or string.format('#L%d-%d', l1, l2))

      if not with_text then return ref .. ' ' end

      local lines = vim.fn.getregion(vim.fn.getpos 'v', vim.fn.getpos '.', { type = vmode })
      local fence = '```' .. vim.bo.filetype
      return PASTE_START
        .. ref .. '\n' .. fence .. '\n' .. table.concat(lines, '\n') .. '\n```\n'
        .. PASTE_END
    end

    local function send_selection(with_text)
      local payload = selection_payload(with_text)
      vim.api.nvim_feedkeys(vim.keycode '<Esc>', 'nx', false)
      if payload then send(payload) end
    end

    -- ── Buffer reload ───────────────────────────────────────────────
    -- Agents edit files on disk; pick the changes up without prompting.

    vim.o.autoread = true
    vim.api.nvim_create_autocmd(
      { 'FocusGained', 'BufEnter', 'TermLeave', 'WinClosed', 'CursorHold' },
      {
        group = vim.api.nvim_create_augroup('agents_checktime', { clear = true }),
        callback = function()
          if vim.fn.mode() == 'c' or vim.fn.getcmdwintype() ~= '' then return end
          vim.cmd 'silent! checktime'
        end,
      }
    )

    -- ── Keymaps ─────────────────────────────────────────────────────

    vim.keymap.set('n', '<leader>ap', function() toggle_agent('pi') end,
      { desc = 'agent.pi', silent = true })

    vim.keymap.set('n', '<leader>ac', function() toggle_agent('claude') end,
      { desc = 'agent.claude_code', silent = true })

    vim.keymap.set('n', '<leader>at', function() toggle_agent('terminal') end,
      { desc = 'agent.terminal', silent = true })

    vim.keymap.set('n', '<leader>aa', function()
      toggle_agent(last_agent or 'pi')
    end, { desc = 'agent.toggle_last', silent = true })

    vim.keymap.set('v', '<leader>as', function() send_selection(false) end,
      { desc = 'agent.send_reference', silent = true })

    vim.keymap.set('v', '<leader>aS', function() send_selection(true) end,
      { desc = 'agent.send_selection', silent = true })

    vim.keymap.set('n', '<leader>af', function()
      local ref = buffer_ref()
      if ref then send(ref .. ' ') end
    end, { desc = 'agent.send_file', silent = true })

    vim.keymap.set('n', '<leader>ab', '<cmd>ClaudeCodeAdd %<cr>',
      { desc = 'agent.add_buffer', silent = true })

    vim.keymap.set('n', '<leader>ay', '<cmd>ClaudeCodeDiffAccept<cr>',
      { desc = 'agent.diff_accept', silent = true })

    vim.keymap.set('n', '<leader>an', '<cmd>ClaudeCodeDiffDeny<cr>',
      { desc = 'agent.diff_deny', silent = true })

    -- Global toggle with C-` (terminal muscle memory)
    vim.keymap.set({ 'n', 't' }, '<C-`>', function()
      toggle_agent(last_agent or 'terminal')
    end, { desc = 'agent.toggle', silent = true })

    -- Terminal mode: easy escape back to normal mode
    vim.keymap.set('t', '<C-\\><C-n>', '<C-\\><C-n>', { desc = 'terminal.escape' })
    vim.keymap.set('t', '<Esc><Esc>', '<C-\\><C-n>', { desc = 'terminal.escape' })

    -- ── Display registration ────────────────────────────────────────
    env.display.register {
      id     = 'agents.terminal',
      kind   = 'float',
      module = 'agents',
      desc   = 'Floating terminal for AI coding agents (pi, claude code)',
    }
  end,
}

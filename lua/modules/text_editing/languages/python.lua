-- lua/languages/python.lua

---@type LanguageSpec
return {
  ft = { 'python' },

  treesitter = {
    parsers = { 'python' },
  },

  lsp = {
    basedpyright = {
      install = true,
      config = {
        cmd = { 'basedpyright-langserver', '--stdio' },
        root_dir = function(fname)
          return require('env').python_env.find_project_root(fname)
            or require('lspconfig.util').root_pattern('.git')(fname)
        end,
        before_init = function(_, config)
          local python = require('env').python_env.python_for_root(config.root_dir)
          local venv_dir = python:match '^(.+)/bin/python$' or python:match '^(.+)/Scripts/python$'

          config.settings.python = config.settings.python or {}
          config.settings.python.pythonPath = python
          if venv_dir then
            -- basedpyright reads venvPath/venv from the 'python' namespace,
            -- NOT from 'basedpyright' (same as upstream pyright).
            config.settings.python.venvPath = vim.fn.fnamemodify(venv_dir, ':h')
            config.settings.python.venv = vim.fn.fnamemodify(venv_dir, ':t')
          end
        end,
        settings = {
          basedpyright = {
            analysis = {
              autoSearchPaths = true,
              useLibraryCodeForTypes = true,
              diagnosticMode = 'workspace',
              typeCheckingMode = 'standard',
              -- NOTE: do NOT add diagnosticSeverityOverrides here for
              -- noisy untyped-library rules (reportMissingTypeStubs,
              -- reportUnknown*, reportAny, reportUnusedCallResult).
              -- Confirmed via raw LSP log: basedpyright receives this
              -- exact payload correctly on the wire (both the
              -- workspace/didChangeConfiguration push and its own
              -- workspace/configuration pull for "basedpyright.analysis"
              -- round-trip with the right values), but does not apply it
              -- to diagnostics in this environment/version -- a real
              -- basedpyright quirk, not a config bug here. A project-file
              -- pyrightconfig.json/[tool.basedpyright] with the identical
              -- settings DOES get honored. Per-project overrides for this
              -- reason belong in that project's own config (e.g.
              -- x7-tools's pyproject.toml [tool.basedpyright]), not here.
              inlayHints = {
                variableTypes = true,
                functionReturnTypes = true,
                callArgumentNames = true,
                pytestParameters = true,
              },
            },
          },
        },
      },
    },

    ruff = {
      install = true,
      config = {
        cmd = { 'ruff', 'server' },
        root_dir = function(fname)
          return require('env').python_env.find_project_root(fname)
            or require('lspconfig.util').root_pattern('.git')(fname)
        end,
        on_attach = function(client, _)
          -- Disable ruff hover: it only shows lint rule docs,
          -- not symbol info. basedpyright covers hover.
          client.server_capabilities.hoverProvider = false
        end,
        init_options = {
          settings = {
            lint = { enable = true },
            format = { enable = true },
            organizeImports = true,
            fixAll = true,
          },
        },
      },
    },
  },

  formatters = {
    {
      name = 'ruff_format',
      -- ruff LSP mason package covers this; no separate mason_package needed
      mason_package = false,
      config = {
        condition = function(_, ctx)
          return require('env').python_env.find_project_root(ctx.filename) ~= nil
        end,
      },
    },
    {
      name = 'ruff_organize_imports',
      mason_package = false,
    },
  },
}

-- lua/modules/text_editing/languages/matlab.lua
-- MATLAB/Simulink .m file support.
--
-- Stack:
--   LSP:        matlab-language-server (MathWorks, mason-managed)
--   Treesitter: matlab parser (nvim-treesitter ships queries for it)
--
-- Scope: this is for .m text editing (navigation, completion, diagnostics)
-- only — Simulink model (.slx) diagram editing has no text-editor equivalent
-- and stays in the MATLAB IDE. MATLAB_ROOT is read from the environment so
-- this works across machines/releases without editing the config; falls
-- back to this project's current install path if unset.
--
-- No DAP integration: MathWorks doesn't ship a debug adapter for MATLAB.
-- Interactive debugging (dbstop/dbstep) stays in the MATLAB IDE or a
-- terminal MATLAB session — there's nothing here for nvim-dap to hook.

return {
  ft = { 'matlab' },

  lsp = {
    matlab_ls = {
      install = true,
      config = {
        cmd = { 'matlab-language-server', '--stdio' },
        root_dir = function(fname)
          return require('lspconfig.util').root_pattern(
            'X7_FCS.prj', -- system-68 project root marker
            '.git'
          )(fname)
        end,
        settings = {
          MATLAB = {
            indexWorkspace = true,
            installPath = os.getenv 'MATLAB_ROOT' or '/opt/matlab/R2025b',
            matlabConnectionTiming = 'onStart',
            telemetry = false,
          },
        },
      },
    },
  },

  treesitter = {
    parsers = { 'matlab' },
  },
}

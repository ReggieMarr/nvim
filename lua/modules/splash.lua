-- lua/modules/splash.lua
-- Startup splash screen (mirrors the Doom Emacs dashboard): the x7-cavorite
-- image over "Everything is mutable.", drawn with vim.ui.img (Neovim 0.13+,
-- kitty graphics protocol, PNG only).
--
-- Opens only when started bare (no file args, no stdin).  `:Splash` reopens it.
--
-- Domain: splash

local env = require 'env'

return env.module.register {
  name = 'splash',
  domain = 'splash',
  depends_on = { 'interface' },
  optional_deps = {},

  plugins = {},

  setup = function()
    local splash = require 'lib.splash'
    local image = vim.fs.joinpath(vim.fn.stdpath 'config', 'assets', 'cavorite_x7.png')
    local group = vim.api.nvim_create_augroup('splash_start', { clear = true })

    vim.api.nvim_create_autocmd('StdinReadPost', {
      group = group, callback = function() vim.g.splash_stdin = true end,
    })
    vim.api.nvim_create_autocmd('VimEnter', {
      group = group, nested = true, callback = function() splash.maybe_open(image) end,
    })
    vim.api.nvim_create_user_command('Splash', function() splash.open(image) end,
      { desc = 'Show the startup splash' })

    env.display.register {
      id     = 'splash.screen',
      kind   = 'buffer',
      module = 'splash',
      desc   = 'Startup splash image and tagline',
    }
  end,
}

local M = {}

M.parsers = {
  'bash',
  'css',
  'dockerfile',
  'go',
  'gomod',
  'gosum',
  'gowork',
  'hcl',
  'helm',
  'html',
  'javascript',
  'json',
  'lua',
  'markdown',
  'markdown_inline',
  'mermaid',
  'python',
  'query',
  'terraform',
  'toml',
  'tsx',
  'typescript',
  'vim',
  'vimdoc',
  'yaml',

  -- 'c',
  -- 'diff',
  -- 'git_config',
  -- 'gitignore',
  -- 'luadoc',
  -- 'regex',
  -- 'scss',
  -- 'svelte',
  -- 'vue',
}

vim.api.nvim_create_autocmd('BufWinEnter', {
  desc = 'Use native Treesitter folds in new windows',
  group = vim.api.nvim_create_augroup('nvim2-native-treesitter-folds', { clear = true }),
  callback = function(args)
    if not vim.b[args.buf].nvim2_treesitter_folds then return end
    vim.wo.foldexpr = 'v:lua.vim.treesitter.foldexpr()'
    vim.wo.foldmethod = 'expr'
  end,
})

function M.attach_folds(buf)
  vim.b[buf].nvim2_treesitter_folds = true
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    vim.wo[win].foldexpr = 'v:lua.vim.treesitter.foldexpr()'
    vim.wo[win].foldmethod = 'expr'
    vim.wo[win].foldlevel = 99
  end
end

local function maintain_parsers()
  if #M.parsers == 0 then return end
  assert(vim.fn.executable 'tree-sitter' == 1, 'Treesitter parser installation requires tree-sitter on PATH')
  local treesitter = require 'nvim-treesitter'
  treesitter.install(M.parsers):wait(300000)
  treesitter.update(M.parsers):wait(300000)
  local installed = treesitter.get_installed 'parsers'
  for _, parser in ipairs(M.parsers) do
    assert(vim.tbl_contains(installed, parser), 'Treesitter parser installation failed: ' .. parser)
  end
end

function M.setup_parser_command()
  vim.api.nvim_create_user_command('Nvim2ParsersInstallSync', maintain_parsers, { desc = 'Install Treesitter parsers synchronously' })
end

return M

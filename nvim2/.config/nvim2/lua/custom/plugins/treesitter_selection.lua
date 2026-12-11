vim.keymap.set('n', '<C-Space>', function()
  if vim.fn.visualmode() ~= 'v' and not vim.treesitter.get_parser(nil, nil, { error = false }) then
    -- Neovim 0.13.0 clears the LSP range cache when it resets the previous Visual mode.
    return '<Esc>v<Esc>v' .. vim.v.count1 .. 'an'
  end
  return 'van'
end, { expr = true, remap = true, desc = 'Start native node selection' })
vim.keymap.set('x', '<C-Space>', 'an', { remap = true, desc = 'Expand native node selection' })
vim.keymap.set('x', '<BS>', 'in', { remap = true, desc = 'Shrink native node selection' })

local function displayed_context(win)
  local width = vim.api.nvim_win_get_width(win)
  for _, candidate in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local config = vim.api.nvim_win_get_config(candidate)
    if config.win == win and config.row == 0 and config.width > width / 2 then
      local buffer = vim.api.nvim_win_get_buf(candidate)
      return vim.api.nvim_buf_get_lines(buffer, 0, -1, false)
    end
  end
  return {}
end

local function expect_context(line, expected)
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_cursor(win, { line, 0 })
  vim.cmd 'normal! zt'
  -- The sticky lines stop above the cursor.
  vim.api.nvim_win_set_cursor(win, { line + 10, 0 })
  -- Headless checks run inside a command before the main loop dispatches WinScrolled.
  vim.api.nvim_exec_autocmds('WinScrolled', { modeline = false })
  local actual
  local matched = vim.wait(2000, function()
    vim.cmd.redraw()
    actual = displayed_context(win)
    return vim.deep_equal(actual, expected)
  end)
  assert(matched, ('Expected context %s, got %s'):format(vim.inspect(expected), vim.inspect(actual)))
end

local function check_document(path, context, body, next_section, expected)
  local lines = vim.list_extend(vim.deepcopy(context), body)
  local next_line = #lines + 1
  vim.list_extend(lines, next_section)
  vim.list_extend(lines, vim.fn['repeat']({ '' }, 10))
  assert(vim.fn.writefile(lines, path) == 0)
  vim.cmd.edit(path)
  vim.wo.scrolloff = 0
  vim.wo.foldenable = false
  expect_context(#context + 6, expected or context)
  expect_context(next_line, {})
end

local temporary = vim.fn.tempname()
vim.fn.mkdir(temporary, 'p')
vim.lsp.enable({ 'markdown_oxide', 'yamlls', 'helm_ls' }, false)

local ok, failure = xpcall(function()
  if vim.treesitter.language.add 'markdown' then
    check_document(
      temporary .. '/guide.md',
      { '# Guide', '## Setup', '### Configuration', '#### Database' },
      vim.fn['repeat']({ '', 'Configuration details.' }, 20),
      { '# Appendix', 'Other content.' }
    )
  end

  if vim.treesitter.language.add 'yaml' then
    assert(vim.fn.writefile({ 'apiVersion: v2', 'name: fixture', 'version: 0.1.0' }, temporary .. '/Chart.yaml') == 0)
    local entries = {}
    for index = 1, 40 do
      entries[index] = ('      setting%d: %d'):format(index, index)
    end
    check_document(temporary .. '/values.yaml', { 'global:', '  baseConfigProperties:', '    db:' }, entries, { 'other: value' })
    local keys = {}
    for level = 1, 12 do
      keys[level] = ('%slevel%d:'):format(('  '):rep(level - 1), level)
    end
    for index = 1, #entries do
      entries[index] = ('  '):rep(9) .. entries[index]
    end
    check_document(temporary .. '/nested.yaml', keys, entries, { 'other: value' }, vim.list_slice(keys, 3))
  end
end, debug.traceback)
vim.fn.delete(temporary, 'rf')
assert(ok, failure)

io.stdout:write 'Nvim2 sticky context checks passed\n'
vim.cmd 'qa!'

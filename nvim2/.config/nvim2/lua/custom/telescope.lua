local M = {}

local builtin = require 'telescope.builtin'
local query_sorter = require 'custom.telescope_sorter'
local excluded_patterns = { '^%.git/', '/%.git/', '^node_modules/', '/node_modules/' }
local hidden_grep_args = { '--hidden', '--glob', '!**/.git/*', '--glob', '!**/node_modules/*' }

local function hidden_file_command()
  for _, executable in ipairs { 'fd', 'fdfind' } do
    if vim.fn.executable(executable) == 1 then return { executable, '--type', 'f', '--hidden', '--exclude', '.git', '--exclude', 'node_modules' } end
  end

  if vim.fn.executable 'rg' == 1 then return { 'rg', '--files', '--hidden', '--glob', '!**/.git/*', '--glob', '!**/node_modules/*' } end
end

function M.file_options(opts)
  local find_command = hidden_file_command()
  return vim.tbl_extend('force', {
    hidden = find_command == nil,
    no_ignore = false,
    find_command = find_command,
    file_ignore_patterns = excluded_patterns,
  }, opts or {})
end

function M.grep_args() return vim.deepcopy(hidden_grep_args) end

function M.grep_options(opts)
  return vim.tbl_extend('force', {
    additional_args = M.grep_args(),
    file_ignore_patterns = excluded_patterns,
  }, opts or {})
end

function M.find_files(opts) builtin.find_files(M.file_options(opts)) end

function M.live_grep(opts) builtin.live_grep(M.grep_options(opts)) end

function M.promote_yank(register)
  local index = tonumber(register)
  if not index or index < 1 or index > 9 then error 'yank history register must be between 1 and 9' end

  local selected = vim.fn.getreginfo(tostring(index))
  for destination = index, 2, -1 do
    vim.fn.setreg(tostring(destination), vim.fn.getreginfo(tostring(destination - 1)))
  end
  vim.fn.setreg('1', selected)
  vim.fn.setreg('"', selected)
end

function M.yank_history(opts)
  opts = opts or {}
  local registers = {}
  for index = 1, 9 do
    local register = tostring(index)
    if vim.fn.getreg(register, 1) ~= '' then registers[#registers + 1] = register end
  end
  if #registers == 0 then
    vim.notify('Yank history is empty', vim.log.levels.INFO)
    return
  end

  local actions = require 'telescope.actions'
  local action_state = require 'telescope.actions.state'
  local conf = require('telescope.config').values
  require('telescope.pickers')
    .new(opts, {
      prompt_title = 'Yank history',
      finder = require('telescope.finders').new_table {
        results = registers,
        entry_maker = require('telescope.make_entry').gen_from_registers(opts),
      },
      sorter = conf.generic_sorter(opts),
      attach_mappings = function(prompt_bufnr)
        actions.select_default:replace(function()
          local selection = action_state.get_selected_entry()
          if not selection then return end
          actions.close(prompt_bufnr)
          M.promote_yank(selection.value)
        end)
        return true
      end,
    })
    :find()
end

function M.nearest_git_root() return require('custom.project').buffer_git_root(0) or vim.fn.getcwd() end

local function open_commit_patch(revision, cwd)
  local source_window = vim.api.nvim_get_current_win()
  vim.system(
    { 'git', 'show', '--format=fuller', '--patch', '--diff-merges=first-parent', '--no-color', '--no-ext-diff', '--no-textconv', revision, '--' },
    { cwd = cwd, text = true },
    vim.schedule_wrap(function(result)
      if result.code ~= 0 then
        vim.notify(('Could not show commit %s: %s'):format(revision, vim.trim(result.stderr)), vim.log.levels.ERROR)
        return
      end
      if vim.api.nvim_get_current_win() ~= source_window then return end

      local buffer = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(buffer, 0, -1, false, vim.split(result.stdout:gsub('\n$', ''), '\n', { plain = true }))
      vim.bo[buffer].bufhidden = 'wipe'
      vim.bo[buffer].modifiable = false
      vim.bo[buffer].readonly = true
      vim.bo[buffer].filetype = 'git'
      vim.cmd.tabnew()
      vim.api.nvim_win_set_buf(0, buffer)
    end)
  )
end

local function commit_review_mappings(prompt_buffer, map)
  local actions = require 'telescope.actions'
  local state = require 'telescope.actions.state'
  for _, key in ipairs { '<C-r>m', '<C-r>s', '<C-r>h' } do
    map({ 'i', 'n' }, key, { '<Nop>', type = 'command' })
  end
  actions.select_default:replace(function()
    local entry = state.get_selected_entry()
    if not entry then return end
    local cwd = state.get_current_picker(prompt_buffer).cwd
    actions.close(prompt_buffer)
    open_commit_patch(entry.value, cwd)
  end)
  return true
end

function M.document_symbols()
  local buffer = vim.api.nvim_get_current_buf()
  local supported = vim
    .iter(vim.lsp.get_clients { bufnr = buffer })
    :any(function(client) return client:supports_method('textDocument/documentSymbol', buffer) end)
  if not supported then
    vim.notify('No attached language server provides document symbols for this buffer', vim.log.levels.INFO)
    return
  end
  builtin.lsp_document_symbols()
end

function M.setup()
  require('telescope').setup {
    defaults = {
      file_sorter = query_sorter.new,
      generic_sorter = query_sorter.new,
      sorting_strategy = 'ascending',
      layout_config = { prompt_position = 'top' },
      history = { path = vim.fs.joinpath(vim.fn.stdpath 'state', 'telescope_history') },
    },
    pickers = {
      find_files = M.file_options(),
      live_grep = M.grep_options(),
      git_commits = { attach_mappings = commit_review_mappings },
    },
    extensions = {
      ['ui-select'] = { require('telescope.themes').get_dropdown() },
    },
  }
  require('telescope').load_extension 'ui-select'

  vim.keymap.set(
    'n',
    '<leader>/',
    function()
      builtin.current_buffer_fuzzy_find(require('telescope.themes').get_dropdown {
        winblend = 0,
        previewer = false,
      })
    end,
    { desc = '[/] Fuzzily search in current buffer' }
  )
  vim.keymap.set('n', '<leader>sf', M.find_files, { desc = '[S]earch [F]iles' })
  vim.keymap.set('n', '<leader>sg', M.live_grep, { desc = '[S]earch by [G]rep' })
  vim.keymap.set('n', '<leader>sq', builtin.quickfix, { desc = '[S]earch [Q]uickfix list' })
  vim.keymap.set('n', '<leader>sl', builtin.loclist, { desc = '[S]earch [L]ocation list' })
  vim.keymap.set('n', '<leader>sc', function() builtin.git_commits { cwd = M.nearest_git_root() } end, { desc = '[S]earch Git [c]ommits (full patch)' })
  vim.keymap.set('n', '<leader>sj', builtin.jumplist, { desc = '[S]earch [J]ump list' })
  vim.keymap.set('n', '<leader>sM', builtin.marks, { desc = '[S]earch native [M]arks' })
  vim.keymap.set('n', '<leader>so', M.document_symbols, { desc = '[S]earch document [O]utline' })
  vim.keymap.set('n', '<leader>sy', M.yank_history, { desc = '[S]earch [Y]ank history' })
  vim.keymap.set('n', '<leader>sF', function()
    local root = M.nearest_git_root()
    M.find_files { cwd = root, prompt_title = 'Find Files: ' .. root }
  end, { desc = '[S]earch [F]iles in nearest Git root' })
  vim.keymap.set('n', '<leader>sG', function()
    local root = M.nearest_git_root()
    M.live_grep { cwd = root, prompt_title = 'Live Grep: ' .. root }
  end, { desc = '[S]earch by [G]rep in nearest Git root' })
end

return M

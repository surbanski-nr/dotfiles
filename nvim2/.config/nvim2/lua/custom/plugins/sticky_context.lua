local api = vim.api
local max_lines = 10
local context_types = {
  markdown = { section = true },
  yaml = { block_mapping_pair = true, block_sequence_item = true },
}

local enabled = true
local context_window
local update_id = 0

local function close_context()
  if context_window and api.nvim_win_is_valid(context_window) then api.nvim_win_close(context_window, true) end
  context_window = nil
end

local function context_rows(root, types, top, limit)
  -- Use the scope of the first line that the overlay leaves visible.
  for offset = 0, limit do
    local row = top + offset
    local node = root:named_descendant_for_range(row, 0, row, 1)
    local rows = {}
    while node and #rows < limit do
      local start = node:start()
      if start < row and types[node:type()] and start ~= rows[#rows] then rows[#rows + 1] = start end
      node = node:parent()
    end
    if #rows <= offset then return rows end
  end
end

local function show(win, buf, rows)
  local gutter = vim.fn.getwininfo(win)[1].textoff
  local width = api.nvim_win_get_width(win) - gutter
  if #rows == 0 or width < 1 then
    close_context()
    return
  end
  local lines = {}
  for index = #rows, 1, -1 do
    local row = rows[index]
    lines[#lines + 1] = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
  end
  local position = { relative = 'win', win = win, row = 0, col = gutter, width = width, height = #lines }
  if not context_window or not api.nvim_win_is_valid(context_window) then
    local scratch = api.nvim_create_buf(false, true)
    vim.bo[scratch].bufhidden = 'wipe'
    vim.bo[scratch].undolevels = -1
    api.nvim_buf_set_lines(scratch, 0, -1, false, lines)
    context_window = api.nvim_open_win(
      scratch,
      false,
      vim.tbl_extend('force', position, { focusable = false, mouse = false, noautocmd = true, style = 'minimal', border = 'none', zindex = 20 })
    )
    vim.wo[context_window].wrap = false
    return
  end
  local scratch = api.nvim_win_get_buf(context_window)
  if not vim.deep_equal(lines, api.nvim_buf_get_lines(scratch, 0, -1, false)) then api.nvim_buf_set_lines(scratch, 0, -1, false, lines) end
  local current = api.nvim_win_get_config(context_window)
  if current.col ~= gutter or current.width ~= width or current.height ~= #lines then api.nvim_win_set_config(context_window, position) end
end

local function update()
  update_id = update_id + 1
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  local lang = vim.treesitter.language.get_lang(vim.bo[buf].filetype)
  local types = context_types[lang]
  if not enabled or not types or vim.bo[buf].buftype ~= '' or api.nvim_win_get_config(win).relative ~= '' then
    close_context()
    return
  end
  local top = vim.fn.line 'w0' - 1
  local limit = math.min(max_lines, vim.fn.winline() - 1, api.nvim_win_get_cursor(win)[1] - top - 1)
  local parser = top > 0 and limit > 0 and vim.treesitter.get_parser(buf, lang, { error = false })
  if not parser then
    close_context()
    return
  end
  local id = update_id
  parser:parse(nil, function(_, trees)
    if id ~= update_id or api.nvim_get_current_win() ~= win or api.nvim_get_current_buf() ~= buf then return end
    local rows = trees and trees[1] and context_rows(trees[1]:root(), types, top, limit) or {}
    show(win, buf, rows)
  end)
end

local group = api.nvim_create_augroup('nvim2-sticky-context', { clear = true })
api.nvim_create_autocmd({ 'BufEnter', 'WinEnter', 'WinScrolled', 'CursorMoved', 'CursorMovedI', 'TextChanged', 'TextChangedI' }, {
  group = group,
  callback = vim.schedule_wrap(update),
})
api.nvim_create_autocmd({ 'BufLeave', 'WinLeave' }, { group = group, callback = close_context })
api.nvim_create_user_command('StickyContextToggle', function()
  enabled = not enabled
  update()
end, { desc = 'Toggle sticky context' })
vim.keymap.set('n', '<leader>tc', '<Cmd>StickyContextToggle<CR>', { desc = '[T]oggle sticky [C]ontext' })

local api = vim.api
local max_lines = 10
local context_types = {
  bash = { function_definition = true },
  go = { function_declaration = true, method_declaration = true, type_spec = true, type_alias = true },
  lua = { function_declaration = true },
  markdown = { section = true },
  python = { class_definition = true, function_definition = true },
  yaml = { block_mapping_pair = true, block_sequence_item = true },
}
local go_type_headers = { struct_type = true, interface_type = true }
local ansible_task_lists = { tasks = true, pre_tasks = true, post_tasks = true, handlers = true, block = true, rescue = true, always = true }

local enabled = true
local context_window
local jump_target
local update_id = 0

local function close_context()
  if context_window and api.nvim_win_is_valid(context_window) then api.nvim_win_close(context_window, true) end
  context_window, jump_target = nil, nil
end

local function child_of_type(node, kind)
  for child in node:iter_children() do
    if child:type() == kind then return child end
  end
end

local function yaml_key(pair, buf)
  local key = pair:field('key')[1]
  if key then return (vim.treesitter.get_node_text(key, buf):gsub([[^(['"])(.*)%1$]], '%2')) end
end

local function ansible_name_row(item, buf, before)
  -- Task lists appear at the document root or under a task-list key.
  local block = item:parent():parent()
  local owner = block and block:parent()
  if not owner or (owner:type() ~= 'document' and not ansible_task_lists[yaml_key(owner, buf)]) then return end

  local content = child_of_type(item, 'block_node')
  local mapping = content and child_of_type(content, 'block_mapping')
  if not mapping then return end
  for pair in mapping:iter_children() do
    local row = pair:start()
    if row >= before then break end
    if yaml_key(pair, buf) == 'name' and pair:field('value')[1] then return row end
  end
end

local function header_row(node, kind, buf, before, ansible)
  if kind == 'type_spec' or kind == 'type_alias' then
    local value = node:field('type')[1]
    if not value or not go_type_headers[value:type()] then return end
  elseif ansible and kind == 'block_sequence_item' then
    local name_row = ansible_name_row(node, buf, before)
    if name_row then return name_row end
  end
  return node:start()
end

local function context_rows(root, types, buf, top, limit, ansible)
  -- Use the scope of the first line that the overlay leaves visible.
  local previous_rows
  for offset = 0, limit do
    local row = top + offset
    local node = root:named_descendant_for_range(row, 0, row, 1)
    local rows = {}
    while node and #rows < max_lines do
      local kind = node:type()
      if types[kind] and node:start() < row then
        local start = header_row(node, kind, buf, row, ansible)
        if start and start ~= rows[#rows] then rows[#rows + 1] = start end
      end
      node = node:parent()
    end
    local height = math.min(#rows, limit)
    if height == offset then return rows, height end
    if height < offset then
      -- Crossing into a shallower scope would expose an earlier line again.
      return previous_rows, offset - 1
    end
    previous_rows = rows
  end
end

local function show(win, buf, rows, height)
  local gutter = vim.fn.getwininfo(win)[1].textoff
  local width = api.nvim_win_get_width(win) - gutter
  if height == 0 or width < 1 then
    close_context()
    return
  end
  local lines = {}
  -- Fit the outer headings on the first line when the overlay has less room.
  for index = #rows, 1, -1 do
    local row = rows[index]
    local text = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
    if lines[1] and index >= height then
      lines[1] = lines[1] .. ' > ' .. vim.trim(text)
    else
      lines[#lines + 1] = text
    end
  end
  jump_target = { buf = buf, row = rows[1] + 1, changedtick = api.nvim_buf_get_changedtick(buf) }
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
  local filetype = vim.bo[buf].filetype
  local lang = vim.treesitter.language.get_lang(filetype)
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
    if not trees or not trees[1] then
      close_context()
      return
    end
    local rows, height = context_rows(trees[1]:root(), types, buf, top, limit, filetype == 'yaml.ansible')
    show(win, buf, rows, height)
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
vim.keymap.set('n', '[C', function()
  local buf = api.nvim_get_current_buf()
  if not jump_target or jump_target.buf ~= buf or jump_target.changedtick ~= api.nvim_buf_get_changedtick(buf) then return end
  if not api.nvim_win_is_valid(context_window) or api.nvim_win_get_config(context_window).win ~= api.nvim_get_current_win() then return end
  if jump_target.row < api.nvim_win_get_cursor(0)[1] then vim.cmd.normal { jump_target.row .. 'G', bang = true } end
end, { desc = 'Jump to sticky context' })

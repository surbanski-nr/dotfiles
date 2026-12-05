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

local function open_document(path, lines)
  assert(vim.fn.writefile(lines, path) == 0)
  vim.cmd.edit(path)
  vim.wo.scrolloff = 0
  vim.wo.foldenable = false
end

local function check_document(path, context, body, next_section, expected)
  local lines = vim.list_extend(vim.deepcopy(context), body)
  local next_line = #lines + 1
  vim.list_extend(lines, next_section)
  vim.list_extend(lines, vim.fn['repeat']({ '' }, 10))
  open_document(path, lines)
  expect_context(#context + 6, expected or context)
  expect_context(next_line, {})
end

local temporary = vim.fn.tempname()
vim.fn.mkdir(temporary, 'p')
vim.lsp.enable(vim.tbl_keys(require('custom.lsp').servers), false)

local ok, failure = xpcall(function()
  if vim.treesitter.language.add 'markdown' then
    local headings = { '# Guide', '## Setup', '### Configuration', '#### Database' }
    check_document(temporary .. '/guide.md', headings, vim.fn['repeat']({ '', 'Configuration details.' }, 20), { '# Appendix', 'Other content.' })
    local outside_context = vim.api.nvim_win_get_cursor(0)
    vim.api.nvim_feedkeys('[C', 'xt', false)
    assert(vim.deep_equal(vim.api.nvim_win_get_cursor(0), outside_context), 'sticky jump moved without a pinned header')
    expect_context(13, headings)
    local before_jump = vim.api.nvim_win_get_cursor(0)
    vim.api.nvim_feedkeys('[C', 'xt', false)
    assert(vim.fn.line '.' == 4, 'sticky jump did not go to the innermost heading')
    vim.api.nvim_feedkeys(vim.keycode '<C-o>', 'xt', false)
    assert(vim.deep_equal(vim.api.nvim_win_get_cursor(0), before_jump), 'jump list did not return to the original position')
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

    local deployment = {
      'kind: Deployment',
      'spec:',
      '  replicas: 1',
      '  selector:',
      '    matchLabels:',
      '      app: logger',
      '  template:',
      '    metadata:',
      '      labels:',
      '        app: logger',
      '    spec:',
      '      securityContext:',
      '        runAsNonRoot: true',
      '        runAsUser: 10001',
      '        runAsGroup: 10001',
      '        seccompProfile:',
      '          type: RuntimeDefault',
      '      containers:',
      '        - name: logger',
      '          command:',
      '            - |',
    }
    vim.list_extend(deployment, vim.fn['repeat']({ '              echo ready' }, 30))
    open_document(temporary .. '/deployment.yaml', deployment)
    expect_context(4, { 'spec: > selector:', '    matchLabels:' })
    expect_context(5, { 'spec: > selector: > matchLabels:' })
    expect_context(8, { 'spec: > template: > metadata:', '      labels:' })
    -- Line 17 stays visible until the context reaches containers on line 18.
    expect_context(13, { 'spec: > template:', '    spec:', '      securityContext:', '        seccompProfile:' })
    expect_context(14, { 'spec: > template: > spec:', '      securityContext:', '        seccompProfile:' })
    expect_context(15, { 'spec:', '  template:', '    spec:' })
    expect_context(18, { 'spec:', '  template:', '    spec:', '      containers:', '        - name: logger', '          command:', '            - |' })

    vim.fn.mkdir(temporary .. '/playbooks', 'p')
    local first_task = {
      '- hosts: all',
      '  name: Deploy application',
      '  tasks:',
      '    - tags: [install]',
      '      "name": Install service',
      '      ansible.builtin.debug:',
      '        msg: |',
    }
    local playbook = vim.list_extend(vim.deepcopy(first_task), vim.fn['repeat']({ '          Installation details' }, 35))
    local next_task = #playbook + 1
    vim.list_extend(playbook, { '    - name: Verify service', '      ansible.builtin.debug:', '        msg: |' })
    vim.list_extend(playbook, vim.fn['repeat']({ '          Verification details' }, 35))
    open_document(temporary .. '/playbooks/site.yml', playbook)
    assert(vim.bo.filetype == 'yaml.ansible')
    local expected = { '  name: Deploy application', '  tasks:', '      "name": Install service', '      ansible.builtin.debug:', '        msg: |' }
    expect_context(#first_task + 6, expected)
    expected[3] = '    - name: Verify service'
    expect_context(next_task + 8, expected)

    open_document(temporary .. '/data.yaml', playbook)
    expected[1] = '- hosts: all'
    expected[3] = '    - tags: [install]'
    expect_context(#first_task + 6, expected)
  end

  if vim.treesitter.language.add 'python' then
    check_document(
      temporary .. '/deploy.py',
      { 'class Deployment:', '    async def deploy(', '        self,', '        target: str,', '    ):' },
      vim.fn['repeat']({ '        await self.prepare(target)' }, 40),
      { '', 'ready = True' },
      { 'class Deployment:', '    async def deploy(' }
    )
  end

  if vim.treesitter.language.add 'go' then
    for index, header in ipairs { 'func deploy() {', 'func (d *Deployment) deploy() {' } do
      check_document(
        temporary .. ('/deploy%d.go'):format(index),
        { 'package deploy', '', header },
        vim.list_extend(vim.fn['repeat']({ '  prepare()' }, 40), { '}' }),
        { '', 'var ready = true' },
        { header }
      )
    end
    check_document(
      temporary .. '/types.go',
      { 'package deploy', '', 'type (', '  Config struct {' },
      vim.list_extend(vim.fn['repeat']({ '    Setting string' }, 40), { '  }', ')' }),
      { '', 'var ready = true' },
      { '  Config struct {' }
    )
    check_document(
      temporary .. '/runner.go',
      { 'package deploy', '', 'type Runner interface {' },
      vim.list_extend(vim.fn['repeat']({ '  Run() error' }, 40), { '}' }),
      { '', 'var ready = true' },
      { 'type Runner interface {' }
    )
  end

  if vim.treesitter.language.add 'lua' then
    for index, header in ipairs { 'local function prepare()', 'function M:deploy()' } do
      check_document(
        temporary .. ('/deploy%d.lua'):format(index),
        { 'local M = {}', '', header },
        vim.list_extend(vim.fn['repeat']({ '  prepare()' }, 40), { 'end' }),
        { '', 'return M' },
        { header }
      )
    end
  end

  if vim.treesitter.language.add 'bash' then
    check_document(temporary .. '/deploy.sh', { 'deploy() {' }, vim.list_extend(vim.fn['repeat']({ '  prepare' }, 40), { '}' }), { '', 'deploy' })
  end

  if vim.treesitter.language.add 'html' then
    check_document(
      temporary .. '/dashboard.html',
      { '<main id="dashboard">', '  <section>' },
      vim.list_extend(vim.fn['repeat']({ '    <p>Status</p>' }, 35), { '  </section>', '</main>' }),
      { '<footer>End</footer>' }
    )
  end

  if vim.treesitter.language.add 'css' then
    check_document(
      temporary .. '/dashboard.css',
      { '@media (min-width: 40em) {', '  .panel {' },
      vim.list_extend(vim.fn['repeat']({ '    color: red;' }, 35), { '  }', '}' }),
      { '.footer { color: blue; }' }
    )
  end

  if vim.treesitter.language.add 'json' then
    check_document(
      temporary .. '/settings.jsonc',
      { '{', '  // Dashboard', '  "settings": {', '    "panels": [' },
      vim.list_extend(vim.fn['repeat']({ '      { "title": "Status" },' }, 35), { '      { "title": "End" }', '    ]', '  },' }),
      { '  "version": 1', '}' },
      { '  "settings": {', '    "panels": [' }
    )
  end

  if vim.treesitter.language.add 'terraform' then
    check_document(
      temporary .. '/main.tf',
      { 'resource "terraform_data" "dashboard" {', '  input = {', '    panels = [' },
      vim.list_extend(vim.fn['repeat']({ '      "Status",' }, 35), { '    ]', '  }', '}' }),
      { 'output "ready" { value = true }' }
    )
  end

  if vim.treesitter.language.add 'dockerfile' then
    local build = { 'FROM debian:stable AS build', 'RUN <<EOF' }
    vim.list_extend(build, vim.fn['repeat']({ '  echo ready' }, 35))
    vim.list_extend(build, { 'EOF', 'COPY . /app' })
    local runtime = 'FROM debian:stable AS runtime'
    local stage_line = #build + 1
    local dockerfile = vim.list_extend(vim.list_extend(build, { runtime }), vim.fn['repeat']({ 'RUN true' }, 35))
    open_document(temporary .. '/Dockerfile', dockerfile)
    expect_context(8, { 'FROM debian:stable AS build', 'RUN <<EOF' })
    expect_context(stage_line, {})
    expect_context(stage_line + 6, { runtime })
  end

  if vim.treesitter.language.add 'typescript' then
    check_document(
      temporary .. '/dashboard.ts',
      { 'export class Dashboard {', '  render() {', '    const update = () => {' },
      vim.list_extend(vim.fn['repeat']({ '      console.log("ready")' }, 35), { '    }', '  }', '}' }),
      { 'export const status = "ready"' }
    )
  end

  if vim.treesitter.language.add 'tsx' then
    check_document(
      temporary .. '/dashboard.tsx',
      { 'export const Dashboard = () => (', '  <main>', '    <section>' },
      vim.list_extend(vim.fn['repeat']({ '      <p>Status</p>' }, 35), { '    </section>', '  </main>', ')' }),
      { 'export const status = "ready"' }
    )
  end

  if vim.treesitter.language.add 'helm' then
    local chart = temporary .. '/chart'
    vim.fn.mkdir(chart .. '/templates', 'p')
    assert(vim.fn.writefile({ 'apiVersion: v2', 'name: dashboard', 'version: 0.1.0' }, chart .. '/Chart.yaml') == 0)
    if vim.treesitter.language.add 'yaml' then
      local headings = {
        'spec:',
        '  template:',
        '    spec:',
        '      {{- if .Values.security }}',
        '      securityContext:',
        '        supplementalGroups:',
      }
      check_document(
        chart .. '/templates/deployment.yaml',
        vim.list_extend({ 'apiVersion: apps/v1', 'kind: Deployment', 'metadata:', '  name: {{ .Release.Name }}' }, headings),
        vim.list_extend(vim.fn['repeat']({ '          - 10001' }, 35), { '      {{- end }}' }),
        { 'status: {}' },
        headings
      )
    end
    check_document(
      chart .. '/templates/_helpers.tpl',
      { '{{- define "dashboard.labels" }}', '{{- with .Values.labels }}' },
      vim.list_extend(vim.fn['repeat']({ '  {{ . | toYaml }}' }, 35), { '{{- end }}', '{{- end }}' }),
      { '{{- /* Next helper */ -}}' }
    )
  end
end, debug.traceback)
vim.fn.delete(temporary, 'rf')
assert(ok, failure)

io.stdout:write 'Nvim2 sticky context checks passed\n'
vim.cmd 'qa!'

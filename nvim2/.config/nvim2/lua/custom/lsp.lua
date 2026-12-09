local M = {}
local mason_root = vim.fn.stdpath 'data' .. '/mason'

M.uses_mise = vim.env.NVIM2_TOOL_PROVIDER == 'mise'
M.eslint_linter = M.uses_mise and 'eslint' or 'eslint_d'
M.typescript_server = M.uses_mise and 'tsc' or 'ts_ls'
M.mason_plugins = {
  { name = 'mason.nvim', src = 'https://github.com/mason-org/mason.nvim' },
  { name = 'mason-lspconfig.nvim', src = 'https://github.com/mason-org/mason-lspconfig.nvim' },
  { name = 'mason-tool-installer.nvim', src = 'https://github.com/WhoIsSethDaniel/mason-tool-installer.nvim' },
}

M.mason = {
  -- CSS, HTML and JSON otherwise install the same npm package concurrently.
  max_concurrent_installers = 1,
  registry_cache = {
    refresh = vim.env.DOTFILES_OFFLINE_RELEASE_ROOT == nil,
  },
}

---@type table<string, vim.lsp.Config>
M.servers = {
  ansiblels = {},
  bashls = {},
  cssls = {},
  docker_language_server = {},
  gopls = { cmd_env = require('custom.go').env() },
  helm_ls = {},
  html = {},
  jsonls = {},
  markdown_oxide = {},
  pyright = {},
  ruff = {
    on_attach = function(client) client.server_capabilities.hoverProvider = false end,
  },
  taplo = {},
  terraformls = {},
  yamlls = {
    settings = {
      redhat = { telemetry = { enabled = false } },
      yaml = { format = { enable = false } },
    },
  },
  lua_ls = {
    on_init = function(client)
      client.server_capabilities.documentFormattingProvider = false

      if client.workspace_folders then
        local path = client.workspace_folders[1].name
        if path ~= vim.fn.stdpath 'config' and (vim.uv.fs_stat(path .. '/.luarc.json') or vim.uv.fs_stat(path .. '/.luarc.jsonc')) then return end
      end

      local current_settings = client.config.settings --[[@as lspconfig.settings.lua_ls]]
      client.config.settings.Lua = vim.tbl_deep_extend('force', current_settings.Lua, {
        runtime = {
          version = 'LuaJIT',
          path = { 'lua/?.lua', 'lua/?/init.lua' },
        },
        workspace = {
          checkThirdParty = false,
          library = {
            vim.env.VIMRUNTIME,
            '${3rd}/luv/library',
            '${3rd}/busted/library',
          },
        },
      })
    end,
    settings = {
      Lua = {
        format = { enable = false },
      },
    },
  },
}

if M.uses_mise then
  M.servers.lua_ls.cmd = {
    'lua-language-server',
    '--logpath=' .. vim.fs.joinpath(vim.fn.stdpath 'state', 'lua-language-server'),
    '--metapath=' .. vim.fs.joinpath(vim.fn.stdpath 'cache', 'lua-language-server'),
  }
  M.servers.tsc = {
    filetypes = { 'javascript', 'javascriptreact', 'typescript', 'typescriptreact' },
    -- Reuse ts_ls's workspace detection, including its exclusion of Deno projects.
    root_dir = function(bufnr, on_dir) vim.lsp.config.ts_ls.root_dir(bufnr, on_dir) end,
    cmd = function(dispatchers, config)
      local command = 'tsc'
      local local_tsc = vim.fs.joinpath(config.root_dir, 'node_modules', '.bin', 'tsc')
      if vim.fn.executable(local_tsc) == 1 then
        local result = vim.system({ local_tsc, '--version' }, { text = true, timeout = 5000 }):wait()
        local version = vim.version.parse(result.stdout or '')
        if result.code == 0 and version and version.major >= 7 then command = local_tsc end
      end
      return vim.lsp.rpc.start({ command, '--lsp', '--stdio' }, dispatchers, { cwd = config.root_dir })
    end,
  }
else
  M.servers.ts_ls = {}
  -- Mason keeps Ansible CLI inside ansible-lint's virtual environment.
  M.servers.ansiblels.cmd_env = {
    PATH = table.concat({ vim.env.PATH or '/usr/bin:/bin', mason_root .. '/bin', mason_root .. '/packages/ansible-lint/venv/bin' }, ':'),
  }
end

M.tools = {
  { 'actionlint', version = 'v1.7.10' },
  { 'ansible-language-server', version = '1.2.3' },
  { 'ansible-lint', version = '26.1.1' },
  { 'bash-language-server', version = '5.6.0' },
  { 'css-lsp', version = '4.10.0' },
  { 'debugpy', version = '1.8.22' },
  { 'delve', version = 'v1.27.2' },
  { 'docker-language-server', version = 'v0.20.1' },
  { 'eslint_d', version = '15.0.3' },
  { 'goimports', version = 'v0.51.0' },
  { 'golangci-lint', version = 'v2.14.0' },
  { 'gopls', version = 'v0.23.0' },
  { 'hadolint', version = 'v2.15.1' },
  { 'helm-ls', version = 'v0.5.4' },
  { 'html-lsp', version = '4.10.0' },
  { 'json-lsp', version = '4.10.0' },
  { 'lua-language-server', version = '3.17.1' },
  { 'markdown-oxide', version = 'v0.25.12' },
  { 'prettier', version = '3.9.6' },
  { 'pyright', version = '1.1.408' },
  { 'ruff', version = '0.16.1' },
  { 'shellcheck', version = 'v0.11.0' },
  { 'shfmt', version = 'v3.13.1' },
  { 'stylua', version = 'v2.3.1' },
  { 'taplo', version = '0.10.0' },
  { 'terraform-ls', version = 'v0.38.3' },
  { 'tflint', version = 'v0.64.0' },
  { 'tree-sitter-cli', version = 'v0.26.11' },
  { 'typescript-language-server', version = '5.3.0' },
  { 'yaml-language-server', version = '1.19.2' },
  { 'yamlfmt', version = 'v0.21.0' },
  { 'yamllint', version = '1.38.0' },
}

M.tool_probes = {
  ['actionlint'] = { { 'actionlint', '-version' } },
  ['ansible-language-server'] = { { 'ansible-language-server', '--version' } },
  -- Reporting dependency versions imports the Ansible stack.
  ['ansible-lint'] = { { 'ansible-lint', '--offline', '--version', timeout_ms = 15000 } },
  ['bash-language-server'] = { { 'bash-language-server', '--version' } },
  ['debugpy'] = { { 'debugpy', '--version' }, { 'debugpy-adapter', '--help' } },
  ['delve'] = { { 'dlv', 'version' } },
  ['docker-language-server'] = { { 'docker-language-server', '--version' } },
  ['eslint_d'] = { { M.eslint_linter, '--version' } },
  ['golangci-lint'] = { { 'golangci-lint', 'version' } },
  ['gopls'] = { { 'gopls', 'version' } },
  ['hadolint'] = { { 'hadolint', '--version' } },
  ['helm-ls'] = { { 'helm_ls', 'version' } },
  ['lua-language-server'] = { { 'lua-language-server', '--version' } },
  ['markdown-oxide'] = { { 'markdown-oxide', '--version' } },
  ['prettier'] = { { 'prettier', '--version' } },
  ['pyright'] = { { 'pyright', '--version' } },
  ['ruff'] = { { 'ruff', '--version' } },
  ['shellcheck'] = { { 'shellcheck', '--version' } },
  ['shfmt'] = { { 'shfmt', '--version' } },
  ['stylua'] = { { 'stylua', '--version' } },
  ['taplo'] = { { 'taplo', '--version' } },
  ['terraform-ls'] = { { 'terraform-ls', 'version' } },
  ['tflint'] = { { 'tflint', '--version' } },
  ['tree-sitter-cli'] = { { 'tree-sitter', '--version' } },
  ['typescript-language-server'] = { { M.uses_mise and 'tsc' or 'typescript-language-server', '--version' } },
  ['yamlfmt'] = { { 'yamlfmt', '-version' } },
  ['yamllint'] = { { 'yamllint', '--version' } },
}

function M.probes()
  local probes = {}
  for _, tool in ipairs(M.tools) do
    vim.list_extend(probes, M.tool_probes[tool[1]] or {})
  end
  return probes
end

function M.python_inventory(packages_root)
  local inventory = {}
  for _, package in ipairs(require('custom.tools').inventory(packages_root)) do
    if package.python then inventory[#inventory + 1] = { name = package.python, version = package.version } end
  end
  return inventory
end

function M.setup_mason()
  vim.pack.add(M.mason_plugins)
  require('mason').setup(M.mason)
  require('mason-lspconfig').setup { automatic_enable = false }
  require('mason-tool-installer').setup {
    ensure_installed = vim.deepcopy(M.tools),
    auto_update = false,
    run_on_start = false,
  }
  vim.api.nvim_create_user_command('Nvim2ToolsInstallSync', function()
    require('custom.tools').check_configuration()
    if #M.tools > 0 then
      local npm_audit = vim.env.NPM_CONFIG_AUDIT
      -- npm can idle until its network timeout after Mason finishes downloads.
      vim.env.NPM_CONFIG_AUDIT = 'false'
      local ok, err = pcall(vim.cmd, 'MasonToolsInstallSync')
      vim.env.NPM_CONFIG_AUDIT = npm_audit
      if not ok then error(err) end
    end
    vim.cmd.Nvim2ParsersInstallSync()
  end, { desc = 'Install Mason tools and Treesitter parsers synchronously' })
end

function M.restore_path()
  local user_bin = vim.env.HOME .. '/bin'
  local venv = vim.env.VIRTUAL_ENV
  venv = venv and venv ~= '' and (venv .. '/bin') or nil
  local function directory(path)
    local stat = path and vim.uv.fs_stat(path)
    return stat and stat.type == 'directory'
  end
  if not directory(venv) then venv = nil end
  local paths = {}
  if venv then paths[#paths + 1] = venv end
  if vim.env.DOTFILES_IGNORE_USER_BIN ~= '1' and directory(user_bin) then paths[#paths + 1] = user_bin end
  for _, entry in ipairs(vim.split(vim.env.PATH or '', ':', { plain = true, trimempty = true })) do
    local mason = M.uses_mise and (entry:match '/mason/bin/*$' or entry:match '/mason/packages/ansible%-lint/venv/bin/*$')
    if entry ~= user_bin and entry ~= venv and not mason then paths[#paths + 1] = entry end
  end
  vim.env.PATH = table.concat(paths, ':')
end

return M

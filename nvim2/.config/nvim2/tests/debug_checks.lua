local profile = dofile(vim.fn.stdpath 'config' .. '/tests/profile.lua')

local dap = require 'dap'
local python = require 'dap-python'
local debugger = require 'custom.debug'
local temporary
local children = {}
local lsp_clients = {}
local adapter_pids = {}
local terminal_jobs = {}
local exit_code

local function configuration(name, overrides)
  local config = vim.iter(dap.configurations.python):find(function(candidate) return candidate.name == 'Python: ' .. name end)
  return vim.tbl_extend('force', vim.deepcopy(assert(config, 'missing Python configuration: ' .. name)), overrides or {})
end

local function write(path, lines)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  assert(vim.fn.writefile(lines, path) == 0, 'could not write debugger fixture: ' .. path)
end

local function wait_for(predicate, message, milliseconds) assert(vim.wait(milliseconds or 10000, predicate, 10), message) end

local function response(request)
  local done, result, failure = false, nil, nil
  request(function(err, body)
    failure, result, done = err, body, true
  end)
  wait_for(function() return done end, 'debug adapter request timed out')
  assert(not failure, vim.inspect(failure))
  return result
end

local function evaluate(expression)
  return response(function(callback) dap.session():evaluate(expression, callback) end).result
end

local function project_environment()
  assert(evaluate '__import__("os").getenv("NVIM2_DEBUG_CHECK_ENV") == "project"' == 'True', 'debuggee did not load the project .env')
  assert(evaluate '__import__("os").getenv("NVIM2_DEBUG_CHECK_OUTSIDE") is None' == 'True', 'debuggee loaded .env from Neovim cwd')
end

local function panels_open()
  return vim.iter(vim.api.nvim_list_wins()):any(function(window) return vim.bo[vim.api.nvim_win_get_buf(window)].filetype:match '^dapui_' ~= nil end)
end

local function stopped(line)
  wait_for(function()
    local session = dap.session()
    return session and session.stopped_thread_id and session.current_frame and session.current_frame.line == line
  end, 'Python did not stop at line ' .. line)
  local terminal = dap.session().term_buf
  if terminal then terminal_jobs[vim.bo[terminal].channel] = true end
  local pid = vim.fn.getpid()
  for child_pid in table.concat(vim.fn.readfile(('/proc/%d/task/%d/children'):format(pid, pid)), ' '):gmatch '%d+' do
    local command = io.open('/proc/' .. child_pid .. '/cmdline', 'rb')
    if command then
      local arguments = command:read '*a'
      command:close()
      if arguments:find('debugpy.adapter', 1, true) or arguments:find('debugpy-adapter', 1, true) then adapter_pids[tonumber(child_pid)] = true end
    end
  end
end

local function closed()
  wait_for(function() return next(dap.sessions()) == nil and not panels_open() end, 'debugger session or panels did not close')
  for pid in pairs(adapter_pids) do
    wait_for(function() return not vim.uv.kill(pid, 0) end, 'debugger left an adapter process running')
  end
  for job in pairs(terminal_jobs) do
    wait_for(function() return vim.fn.jobwait({ job }, 0)[1] ~= -1 end, 'debugger left an integrated terminal job running')
  end
  adapter_pids, terminal_jobs = {}, {}
end

local function breakpoint(path, line)
  dap.clear_breakpoints()
  vim.api.nvim_cmd({ cmd = 'edit', args = { path } }, {})
  vim.api.nvim_win_set_cursor(0, { line, 0 })
  dap.set_breakpoint()
end

local function start(path, line, name, overrides)
  breakpoint(path, line)
  dap.run(configuration(name or 'launch file', overrides))
  stopped(line)
end

local function finish(message)
  exit_code = nil
  dap.continue()
  closed()
  assert(exit_code == 0, message)
end

local function fixtures()
  temporary = vim.fn.tempname()
  local project = vim.fs.joinpath(temporary, 'project with spaces')
  local outside = vim.fs.joinpath(temporary, 'outside')
  vim.fn.mkdir(outside, 'p')
  write(vim.fs.joinpath(project, 'pyproject.toml'), { '[project]', 'name = "nvim2-debug-check"', 'version = "0.0.0"' })
  write(vim.fs.joinpath(project, '.env'), { 'NVIM2_DEBUG_CHECK_ENV=project' })
  write(vim.fs.joinpath(outside, '.env'), { 'NVIM2_DEBUG_CHECK_ENV=outside', 'NVIM2_DEBUG_CHECK_OUTSIDE=unexpected' })
  local adapter_python = require('custom.lsp').uses_mise and vim.fn.exepath 'python3'
    or vim.fs.joinpath(vim.fn.stdpath 'data', 'mason', 'packages', 'debugpy', 'venv', 'bin', 'python')
  local venv = vim.fs.joinpath(project, '.venv')
  local creation = vim.system({ adapter_python, '-I', '-B', '-m', 'venv', '--without-pip', venv }, { text = true }):wait(10000)
  assert(creation.code == 0, 'could not create project venv: ' .. (creation.stderr or ''))
  local project_python = vim.fs.joinpath(venv, 'bin', 'python')
  local site = vim.system({ project_python, '-I', '-B', '-c', 'import sysconfig; print(sysconfig.get_path("purelib"))' }, { text = true }):wait(5000)
  assert(site.code == 0, site.stderr)
  write(vim.trim(site.stdout) .. '/project_marker.py', { 'VALUE = 42' })

  local result_file = vim.fs.joinpath(project, 'result.txt')
  local sample = vim.fs.joinpath(project, 'sample.py')
  write(sample, {
    'import os',
    'import sys',
    'import project_marker',
    'value = project_marker.VALUE',
    'result = value + 1',
    'with open("result.txt", "w") as output:',
    '    output.write(str(result))',
  })
  vim.fn.chdir(outside)
  return { project = project, outside = outside, adapter_python = adapter_python, python = project_python, venv = venv, sample = sample, result = result_file }
end

local function check_selection(fixture)
  local sample, venv, project_python = fixture.sample, fixture.venv, fixture.python
  local adapter_python = fixture.adapter_python
  breakpoint(sample, 5)
  assert(debugger.python() == project_python, 'project venv was not selected from outside the project')

  vim.env.VIRTUAL_ENV = venv
  vim.b.nvim2_debug_python = adapter_python
  assert(debugger.python() == adapter_python, 'explicit interpreter did not override the active environment')
  vim.b.nvim2_debug_python = nil
  assert(debugger.python() == project_python, 'active virtual environment was not selected')
  vim.env.VIRTUAL_ENV = vim.fs.joinpath(temporary, 'missing environment')
  local valid, message = pcall(debugger.python)
  assert(not valid and tostring(message):find('VIRTUAL_ENV', 1, true), 'invalid active environment silently fell back to another Python')
  vim.env.VIRTUAL_ENV = nil

  local standalone = vim.fs.joinpath(fixture.outside, 'standalone.py')
  write(standalone, { 'import ssl', 'print(7 * 6)' })
  vim.api.nvim_cmd({ cmd = 'edit', args = { standalone } }, {})
  local release = vim.env.DOTFILES_OFFLINE_RELEASE_ROOT
  local fallback = debugger.python()
  local expected = release and vim.fs.joinpath(release, 'tools', 'python', 'bin', 'python3') or vim.fn.exepath 'python3'
  assert(fallback == expected, 'no-venv application did not select the private release Python or connected PATH fallback')
  local result = vim.system({ fallback, '-I', '-B', standalone }, { text = true }):wait(5000)
  assert(result.code == 0 and vim.trim(result.stdout) == '42', 'selected fallback Python could not run the application: ' .. (result.stderr or ''))
  breakpoint(sample, 5)

  local prompt = vim.fn.input
  local prompts_ok, prompt_error = pcall(function()
    vim.fn.input = function() return '' end
    assert(configuration('launch module').module() == dap.ABORT, 'empty module prompt did not cancel launch')
    assert(configuration('attach to loopback').connect() == dap.ABORT, 'empty port prompt did not cancel attach')
    for _, invalid in ipairs { 'not a port', '0', '65536', '1.5' } do
      vim.fn.input = function() return invalid end
      assert(not pcall(configuration('attach to loopback').connect), 'attach accepted an invalid port: ' .. invalid)
    end
  end)
  vim.fn.input = prompt
  assert(prompts_ok, prompt_error)
end

local function check_launch(fixture)
  start(fixture.sample, 5)
  assert(next(adapter_pids), 'launch did not start an observable debugpy adapter process')
  assert(evaluate 'value' == '42', 'project-only dependency did not load in the selected venv')
  assert(evaluate('sys.prefix == ' .. vim.json.encode(fixture.venv)) == 'True', 'debuggee bypassed pyvenv.cfg')
  assert(evaluate('os.getcwd() == ' .. vim.json.encode(fixture.project)) == 'True', 'launch cwd was not the project root')
  project_environment()
  local pid = tonumber(evaluate 'os.getpid()')
  assert(pid and vim.uv.kill(pid, 0), 'debuggee process is not running')
  wait_for(panels_open, 'debugger panels did not open')
  local scopes = response(function(callback) dap.session():request('scopes', { frameId = dap.session().current_frame.id }, callback) end).scopes
  local variables =
    response(function(callback) dap.session():request('variables', { variablesReference = scopes[1].variablesReference }, callback) end).variables
  assert(
    vim.iter(variables):any(function(variable) return variable.name == 'value' and variable.value == '42' end),
    'locals did not expose the value at the breakpoint'
  )
  dap.step_over()
  stopped(6)
  assert(evaluate 'result' == '43', 'step over did not execute the stopped statement')
  finish 'file launch did not finish successfully'
  assert(vim.fn.readfile(fixture.result)[1] == '43', 'file launch produced the wrong result')
  wait_for(function() return not vim.uv.kill(pid, 0) end, 'file launch left a debuggee process running')

  start(fixture.sample, 5, 'launch module', { module = 'sample' })
  assert(evaluate 'project_marker.VALUE' == '42', 'module launch used the wrong interpreter or import root')
  project_environment()
  finish 'module launch failed'
end

local function check_environment(fixture)
  local project, sample = fixture.project, fixture.sample
  local launch_directory = vim.fs.joinpath(project, 'launch directory')
  local custom_environment = vim.fs.joinpath(project, 'custom.env')
  write(vim.fs.joinpath(launch_directory, '.env'), { 'NVIM2_DEBUG_CHECK_ENV=launch-directory' })
  write(custom_environment, { 'NVIM2_DEBUG_CHECK_ENV=explicit-file' })
  for _, explicit in ipairs { false, true } do
    start(sample, 5, 'launch file', { cwd = launch_directory, envFile = explicit and custom_environment or nil })
    local expected = explicit and 'explicit-file' or 'launch-directory'
    assert(
      evaluate('__import__("os").getenv("NVIM2_DEBUG_CHECK_ENV") == ' .. vim.json.encode(expected)) == 'True',
      'launch cwd or explicit envFile was ignored'
    )
    finish 'launch with custom environment failed'
  end

  assert(vim.fn.delete(vim.fs.joinpath(project, '.env')) == 0, 'could not remove the project .env fixture')
  start(sample, 5)
  assert(evaluate '__import__("os").getenv("NVIM2_DEBUG_CHECK_ENV") is None' == 'True', 'missing project .env fell back to Neovim cwd')
  assert(evaluate '__import__("os").getenv("NVIM2_DEBUG_CHECK_OUTSIDE") is None' == 'True', 'missing project .env loaded unrelated variables')
  finish 'launch without a project .env failed'
  write(vim.fs.joinpath(project, '.env'), { 'NVIM2_DEBUG_CHECK_ENV=project' })
end

local function check_tests(fixture)
  local other_project = vim.fs.joinpath(temporary, 'unrelated pytest project')
  local other_file = vim.fs.joinpath(other_project, 'other.py')
  write(vim.fs.joinpath(other_project, 'pytest.ini'), { '[pytest]' })
  write(other_file, { 'value = 42' })
  vim.api.nvim_cmd({ cmd = 'edit', args = { other_file } }, {})
  local client_id = assert(
    vim.lsp.start {
      name = 'nvim2-debug-check-pyright',
      cmd = function(dispatchers)
        local closed = false
        return {
          request = function(method, _, callback)
            vim.schedule(function() callback(nil, method == 'initialize' and { capabilities = {} } or nil) end)
            return true, 1
          end,
          notify = function() end,
          is_closing = function() return closed end,
          terminate = function()
            closed = true
            dispatchers.on_exit(0, 0)
          end,
        }
      end,
      root_dir = other_project,
    },
    'could not start the unrelated project LSP'
  )
  table.insert(lsp_clients, client_id)
  wait_for(function()
    local client = vim.lsp.get_client_by_id(client_id)
    return client and client.initialized
  end, 'unrelated project LSP did not initialize')

  local test_file = vim.fs.joinpath(fixture.project, 'test_sample.py')
  write(test_file, {
    'import unittest',
    'import project_marker',
    'class SampleTest(unittest.TestCase):',
    '    def test_value(self):',
    '        value = project_marker.VALUE',
    '        self.assertEqual(value, 42)',
    '    def test_not_selected(self):',
    '        self.fail("the cursor-selected test must not run the whole module")',
  })
  breakpoint(test_file, 6)
  debugger.test 'method'
  assert(vim.fn.getcwd() == fixture.outside, 'cursor test changed the working directory')
  stopped(6)
  assert(evaluate 'value' == '42', 'cursor-selected unittest used the wrong venv')
  project_environment()
  finish 'cursor-selected unittest ran an unrelated failing test'

  write(vim.fs.joinpath(fixture.project, 'pytest.ini'), { '[pytest]' })
  python.test_runner = 'unittest'
  breakpoint(test_file, 6)
  debugger.test 'method'
  stopped(6)
  assert(evaluate 'value' == '42', 'explicit test runner used the wrong venv')
  finish 'explicit unittest runner was overridden by project pytest markers'

  local run, captured = dap.run
  dap.run = function(config) captured = config end
  python.test_runner = function() return 'unittest' end
  local ok, message = pcall(debugger.test, 'method')
  dap.run = run
  assert(ok, message)
  assert(
    captured and captured.module == 'unittest' and vim.deep_equal(captured.args, { '-v', 'test_sample.SampleTest.test_value' }),
    'function runner did not produce the cursor-selected unittest command'
  )
  assert(vim.fn.getcwd() == fixture.outside, 'function runner changed the working directory')
  python.test_runner = nil
end

local function check_exception(fixture)
  local exception_file = vim.fs.joinpath(fixture.project, 'exception.py')
  write(exception_file, { 'value = 42', 'raise RuntimeError("nvim2 expected failure")' })
  start(exception_file, 2)
  local reason
  dap.listeners.after.event_stopped['nvim2.checks'] = function(_, event) reason = event.reason end
  dap.continue()
  wait_for(function() return reason == 'exception' and dap.session() and dap.session().stopped_thread_id ~= nil end, 'uncaught Python exception did not stop')
  local info = response(function(callback) dap.session():request('exceptionInfo', { threadId = dap.session().stopped_thread_id }, callback) end)
  assert(info.exceptionId == 'RuntimeError', 'wrong exception reported: ' .. vim.inspect(info))
  dap.continue()
  closed()
  assert(exit_code and exit_code ~= 0, 'uncaught exception exited successfully')
  dap.listeners.after.event_stopped['nvim2.checks'] = nil
end

local function check_termination(fixture)
  local block = vim.fs.joinpath(fixture.project, 'block.py')
  write(block, { 'import os', 'import time', 'value = 42', 'time.sleep(30)' })
  start(block, 4)
  local terminated_pid = tonumber(evaluate 'os.getpid()')
  vim.fn.maparg('<leader>dq', 'n', false, true).callback()
  closed()
  wait_for(function() return not vim.uv.kill(terminated_pid, 0) end, 'terminate left the launched Python process running')

  local exit_pid_file = vim.fs.joinpath(fixture.project, 'exit-pids')
  local exit_child_result
  local exit_child = vim.system(
    { vim.v.progpath, '--headless', "+lua dofile(vim.fn.stdpath('config') .. '/tests/fixtures/debug_exit.lua')" },
    { text = true, timeout = 20000, env = { NVIM2_DEBUG_CHECK_FILE = block, NVIM2_DEBUG_CHECK_PID_FILE = exit_pid_file } },
    function(result) exit_child_result = result end
  )
  table.insert(children, exit_child)
  wait_for(function() return exit_child_result ~= nil end, 'Neovim exit did not complete with a live debug session', 20000)
  assert(exit_child_result.code == 0, 'Neovim exit fixture failed: ' .. vim.inspect(exit_child_result))
  for _, child_pid in ipairs(vim.fn.readfile(exit_pid_file)) do
    wait_for(function() return not vim.uv.kill(tonumber(child_pid), 0) end, 'Neovim exit left a launched Python/adapter process running')
  end
end

local function check_attach(fixture)
  local socket = assert(vim.uv.new_tcp())
  assert(socket:bind('127.0.0.1', 0))
  local port = socket:getsockname().port
  socket:close()
  local ready = vim.fs.joinpath(fixture.project, 'attach-ready')
  local finish_file = vim.fs.joinpath(fixture.project, 'attach-finish')
  local attach_file = vim.fs.joinpath(fixture.project, 'attach.py')
  write(attach_file, {
    'import debugpy',
    'import os',
    'import pathlib',
    'import sys',
    'import time',
    'if sys.argv[1] != "-": debugpy.listen(("127.0.0.1", int(sys.argv[1])))',
    'pathlib.Path(sys.argv[2]).touch()',
    'debugpy.wait_for_client()',
    'value = 42',
    'while not pathlib.Path(sys.argv[3]).exists():',
    '    time.sleep(0.01)',
  })
  local child_result
  local command = require('custom.lsp').uses_mise and { 'debugpy', '--listen', '127.0.0.1:' .. port, attach_file, '-', ready, finish_file }
    or { fixture.adapter_python, '-I', '-B', '-X', 'frozen_modules=off', attach_file, tostring(port), ready, finish_file }
  local child = vim.system(command, { text = true, timeout = 30000, env = { PYTHONDONTWRITEBYTECODE = '1' } }, function(result) child_result = result end)
  table.insert(children, child)
  wait_for(function() return vim.uv.fs_stat(ready) ~= nil or child_result ~= nil end, 'loopback debugpy server did not start')
  assert(not child_result, 'loopback server exited: ' .. vim.inspect(child_result))
  start(attach_file, 10, 'attach to loopback', { connect = { host = '127.0.0.1', port = port } })
  assert(evaluate 'value' == '42', 'attach did not expose the stopped Python frame')
  vim.fn.maparg('<leader>dd', 'n', false, true).callback()
  closed()
  assert(vim.uv.kill(child.pid, 0), 'disconnect killed the externally owned attach process')
  write(finish_file, { '' })
  wait_for(function() return child_result ~= nil end, 'attached process did not finish after disconnect')
  assert(child_result.code == 0, 'attached process failed: ' .. vim.inspect(child_result))
end

local function run()
  if vim.env.NVIM2_CHECK_TOOLS == '0' or not profile.debugger 'python' then
    io.stdout:write 'Nvim2 Python debugger checks skipped: debugger or tool checks disabled\n'
    return
  end

  for _, name in ipairs { 'VIRTUAL_ENV', 'CONDA_PREFIX', 'NVIM2_DEBUG_PYTHON', 'NVIM2_DEBUG_CHECK_ENV', 'NVIM2_DEBUG_CHECK_OUTSIDE' } do
    vim.env[name] = nil
  end
  python.test_runner = nil
  dap.listeners.after.event_exited['nvim2.checks'] = function(_, event) exit_code = event.exitCode end
  local fixture = fixtures()
  check_selection(fixture)
  check_launch(fixture)
  check_environment(fixture)
  check_tests(fixture)
  check_exception(fixture)
  check_termination(fixture)
  check_attach(fixture)
  io.stdout:write 'Nvim2 Python debugger checks passed (launch, venv, project env, variables, step, module, isolated unittest, runner overrides, exception, terminate, Neovim exit, attach)\n'
end

local ok, message = xpcall(run, debug.traceback)
if next(dap.sessions()) ~= nil then
  dap.terminate { all = true, hierarchy = true }
  vim.wait(3000, function() return next(dap.sessions()) == nil end)
end
for _, child in ipairs(children) do
  if vim.uv.kill(child.pid, 0) then child:kill(9) end
end
for _, client_id in ipairs(lsp_clients) do
  local client = vim.lsp.get_client_by_id(client_id)
  if client then client:stop(true) end
end
if temporary then vim.fn.delete(temporary, 'rf') end
if not ok then
  io.stderr:write(message .. '\n')
  vim.cmd 'cquit 1'
else
  vim.cmd 'qa!'
end

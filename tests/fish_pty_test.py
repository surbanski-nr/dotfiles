#!/usr/bin/env python3

import argparse
from collections import Counter
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time

from bash_pty_test import Shell, stop_test


repo = Path(__file__).resolve().parents[1]
fish = shutil.which('fish')


def prepare_home(home, integration):
    home.mkdir()
    (home / 'work with spaces').mkdir()
    (home / 'fish preview.txt').write_text('native-preview-works\n')
    commands = home / 'bin'
    commands.mkdir()
    if not integration:
        for command in ('fzf', 'zoxide', 'oh-my-posh', 'kubectl', 'clear'):
            (commands / command).symlink_to(repo / 'tests/fixtures/fish/command')
    (home / '.bash_profile').write_text(
        'touch "$HOME/.bash-profile-loaded"\n'
    )
    (home / '.oh-my-posh.omp.json').symlink_to(repo / 'oh-my-posh/.oh-my-posh.omp.json')
    (commands / 'kubectx').symlink_to(repo / 'tests/fixtures/fish/command')
    (home / '.extras.fish').write_text(
        'set -gx TEST_FISH_EXTRAS "value with spaces"\n'
    )
    subprocess.run(
        [str(repo / 'bstow'), '-d', str(repo), '-t', str(home), 'stow', 'fish'],
        check=True, stdout=subprocess.DEVNULL, timeout=10,
    )


def open_shell(home, name, integration, login=False, private=False):
    environment = {
        'HOME': str(home),
        'PATH': os.environ['PATH'] if integration else '/usr/bin:/bin',
        'TERM': 'xterm-256color',
        'LANG': 'C.UTF-8',
        'SHELL': fish,
        'XDG_CONFIG_HOME': str(home / '.config'),
        'XDG_DATA_HOME': str(home / '.local/share'),
        'XDG_CACHE_HOME': str(home / '.cache'),
        'XDG_STATE_HOME': str(home / '.local/state'),
        'WORK': str(home / 'work with spaces'),
        'TEST_SHELL_NAME': name,
        'TEST_PROMPT_LOG': str(home / f'prompt-{name}.log'),
        'TEST_FZF_SELECTION': 'printf "fzf-selection-works\\n"',
    }
    if integration and 'MISE_SYSTEM_DATA_DIR' in os.environ:
        environment.update(
            MISE_SYSTEM_DATA_DIR=os.environ['MISE_SYSTEM_DATA_DIR'],
            MISE_DATA_DIR=str(home / '.local/share/mise'),
            MISE_CACHE_DIR=str(home / '.cache/mise'),
            MISE_STATE_DIR=str(home / '.local/state/mise'),
        )
    arguments = [
        fish, '--interactive', '--init-command',
        'function fish_prompt; printf "__FISH_PTY_%s__ " $TEST_SHELL_NAME; end; '
        'function fish_right_prompt; end',
    ]
    if login:
        arguments.append('--login')
    if private:
        arguments.append('--private')
    return Shell(
        home, name, executable=fish, arguments=arguments,
        environment=environment, prompt=f'__FISH_PTY_{name}__ '.encode(),
        terminal_queries=True, completion_marker=True,
    )


def check_startup_and_helpers(home, integration):
    prepare_home(home, integration)
    for login in (False, True):
        with open_shell(home, f'start-{login}', integration, login) as shell:
            output = shell.command(
                'test -t 0; and test -t 1; and test -t 2; '
                'and printf "terminal-ready\\n"; '
                'printf "%s\\n" "$DOTFILES" "$TEST_FISH_EXTRAS" "$NVIM_APPNAME"'
            )
            assert b'\nterminal-ready\n' in output, output
            assert f'\n{repo}\nvalue with spaces\nnvim2\n'.encode() in output, output
            output = shell.command(
                "kc 'one two' 'three; $HOME'; "
                'printf "__STATUS_%s__\\n" $status'
            )
            assert b'\nargc=2 first=<one two> second=<three; $HOME>\n' in output, output
            assert b'\n__STATUS_7__\n' in output, output
            output = shell.command('cdwork; printf "__PWD_%s__\\n" $PWD')
            assert f'\n__PWD_{home / "work with spaces"}__\n'.encode() in output, output
            output = shell.command('..; printf "__PWD_%s__\\n" $PWD')
            assert f'\n__PWD_{home}__\n'.encode() in output, output
            output = shell.command('zz; printf "__PWD_%s__\\n" $PWD')
            assert f'\n__PWD_{home / "work with spaces"}__\n'.encode() in output, output
            if not integration:
                output = shell.command('complete --do-complete "k "')
                assert b'fixture-pod' in output, output
                output = shell.command('kpl api.; printf "__STATUS_%s__\\n" $status')
                assert b'\n__STATUS_0__\n' in output, output
                assert (home / 'work with spaces' / 'api.pod.log').read_text() == 'logs for api.pod\n'
                assert not (home / 'work with spaces' / 'api-other.log').exists()
                output = shell.command('kpl broken; printf "__STATUS_%s__\\n" $status')
                assert b'\n__STATUS_7__\n' in output, output
                assert not list((home / 'work with spaces').glob('*broken-pod.log*'))
            shell.finish(17, command='e')
    assert not (home / '.bash-profile-loaded').exists(), 'Fish sourced Bash startup files'
    assert not (home / '.histfile').exists(), 'Fish started Bash history handling'
    print('Fish PTY: login, plain startup, native configuration and helpers passed')


def check_keyboard_and_reload(home, integration):
    prepare_home(home, integration)
    with open_shell(home, 'keyboard', integration) as shell:
        shell.command('set -g original_path $PATH')
        for reload in (False, True):
            if reload:
                before = Counter(shell.log.read_text().splitlines()) if not integration else None
                output = shell.command(
                    'source "$HOME/.config/fish/config.fish"; '
                    'source "$HOME/.config/fish/config.fish"; '
                    'test (string join : -- $PATH) = (string join : -- $original_path); '
                    'and printf "path-stable\\n"'
                )
                assert b'\npath-stable\n' in output, output
                if not integration:
                    after = Counter(shell.log.read_text().splitlines())
                    assert after - before == Counter(zoxide=1, posh=1), (before, after)
            shell.send(b'printf "line-kept\\n"\x0c')
            if not integration:
                shell.expect(b'\n__BOUND_CLEAR__\n')
            else:
                shell.expect(shell.prompt)
            shell.send(b'\r')
            shell.expect(b'\nline-kept\n')
            shell.expect(shell.prompt)
            shell.command('printf "fzf-selection-works\\n"')
            if integration:
                wait_for_history_timestamp()
            shell.send(b'fzf-selection-works\x12')
            if integration:
                shell.expect(b'printf "fzf-selection-works')
                # Enter first accepts the fzf selection, then executes the command.
                shell.send(b'\r')
                shell.expect(shell.prompt)
            shell.send(b'\r')
            shell.expect(b'\nfzf-selection-works\n')
            shell.expect(shell.prompt)
            if integration:
                shell.command(
                    "set -gx FZF_CTRL_T_COMMAND 'printf \"%s\\n\" \"fish preview.txt\"'"
                )
                shell.send(b'printf "selected <%s>\\n" \x14')
                shell.expect(b'native-preview-works')
                shell.send(b'\r')
                shell.expect(shell.prompt)
                shell.expect(b'fish\\ preview.txt')
                shell.send(b'\r')
                shell.expect(b'\nselected <fish preview.txt>\n')
                shell.expect(shell.prompt)
        shell.send(b'sleep 60\r')
        deadline = time.monotonic() + 5
        child = None
        while time.monotonic() < deadline:
            result = subprocess.run(
                ['pgrep', '--parent', str(shell.pid), '--exact', 'sleep'],
                stdout=subprocess.PIPE, check=False, timeout=2,
            )
            if result.returncode == 0:
                child = int(result.stdout)
                break
            time.sleep(.02)
        assert child is not None, 'foreground process did not start'
        shell.send(b'\x03')
        shell.expect(shell.prompt)
        try:
            os.kill(child, 0)
        except ProcessLookupError:
            pass
        else:
            raise AssertionError('Ctrl-C left the foreground process running')
        shell.finish()
    print('Fish PTY: Ctrl-L, Ctrl-R/fzf, Ctrl-C and idempotent reload passed')


def wait_for_history_timestamp():
    # Fish history merge/reopen only reads entries older than the session's
    # second-resolution birth timestamp. Crossing that boundary avoids hiding
    # just-written commands in a test that opens shells within one second.
    timestamp = int(time.time())
    deadline = time.monotonic() + 2
    while int(time.time()) <= timestamp:
        assert time.monotonic() < deadline, 'history timestamp did not advance'
        time.sleep(.02)


def check_history_and_suggestions(home, integration):
    prepare_home(home, integration)
    with open_shell(home, 'history-writer', integration) as shell:
        shell.command('printf "history-reopen-works\\n"')
        shell.command('printf "autosuggestion-works\\n"')
        shell.finish()
    wait_for_history_timestamp()
    with open_shell(home, 'history-reader', integration) as shell:
        shell.send(b'printf "auto')
        shell.expect(b'suggestion-works')
        shell.send(b'\x1b[C\r')
        shell.expect(b'\nautosuggestion-works\n')
        shell.expect(shell.prompt)
        shell.send(b'printf "history-reopen\x1b[A\r')
        shell.expect(b'\nhistory-reopen-works\n')
        shell.expect(shell.prompt)
        shell.finish()
    print('Fish PTY: persistent history and accepted autosuggestions passed')


def check_shared_history(home, integration):
    prepare_home(home, integration)
    with open_shell(home, 'reader', integration) as reader, open_shell(home, 'writer', integration) as writer:
        reader.command('source "$HOME/.config/fish/config.fish"')
        wait_for_history_timestamp()
        writer.send(b'echo dotfiles-peer-history\r')
        writer.expect(b'\ndotfiles-peer-history\n')
        writer.expect(writer.prompt)
        reader.send(b'false\r')
        reader.expect(reader.prompt)
        result = reader.command('printf "prompt-status=%s\\n" $status; '
                                'builtin history search --exact "echo dotfiles-peer-history"')
        assert b'\nprompt-status=1\necho dotfiles-peer-history\n' in result, result
    with open_shell(home, 'private', integration, private=True) as private:
        result = private.command('echo dotfiles-private-history')
        assert b'\ndotfiles-private-history\n' in result, result
        assert b'private mode' not in private.transcript, private.transcript
    history = (home / '.local/share/fish/fish_history').read_bytes()
    assert b'dotfiles-private-history' not in history
    print('Fish PTY: open sessions merge at each prompt and private history stays private')


def check_history_archive(home, integration):
    prepare_home(home, integration)
    (home / '.extras.fish').write_text('set -g fish_history named\n')
    history = home / '.local/share/fish/named_history'
    history.parent.mkdir(parents=True)
    records = [b'- cmd: echo entry-%d\n  when: 1700000000\n' % index for index in range(90_000)]
    history.write_bytes(b''.join(records))
    with open_shell(home, 'archive', integration) as shell:
        assert history.read_bytes() == b''.join(records[80_000:])
        archive, = Path(f'{history}.d').glob('history-*.fish')
        assert archive.read_bytes() == b''.join(records[:80_000])
        result = shell.command('builtin history search --exact "echo entry-89999"')
        assert b'\necho entry-89999\n' in result, result
    print('Fish PTY: first prompt archives the active named history')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--integration', action='store_true')
    args = parser.parse_args()
    if fish is None:
        raise SystemExit('Fish is required')
    signal.signal(signal.SIGTERM, stop_test)
    signal.signal(signal.SIGINT, stop_test)
    with tempfile.TemporaryDirectory(prefix='dotfiles-fish-pty.') as directory:
        root = Path(directory)
        check_startup_and_helpers(root / 'startup home', args.integration)
        check_keyboard_and_reload(root / 'keyboard home', args.integration)
        check_history_and_suggestions(root / 'history home', args.integration)
        check_shared_history(root / 'shared history home', args.integration)
        check_history_archive(root / 'archive home', args.integration)
    print('Fish PTY tests passed')

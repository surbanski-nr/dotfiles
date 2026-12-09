#!/usr/bin/env python3

import fcntl
import os
from pathlib import Path
import subprocess
import tempfile


script = Path(__file__).resolve().parents[1] / 'scripts/shell-history.py'


def run(*args, environment):
    return subprocess.run(
        args, env=environment, check=True, capture_output=True, timeout=15,
    )


def check_import(home, environment):
    bash_history = home / '.histfile'
    fish_history = home / 'data/fish/fish_history'
    fish_history.parent.mkdir(parents=True)
    multiline = b"printf '%s\\n' 'one\ntwo\\n'"
    bash_original = b'legacy command\n#1700000000\n' + multiline + b'\n'
    bash_history.write_bytes(bash_original + b'#1700000001\n same but private\n')
    fish_original = (b'- cmd: echo fish-only\n  when: 1700000002\n'
                     b'- cmd: printf \'%s\' \'first\\n#123 text\\nlast\'\n  when: 1700000003\n')
    fish_history.write_bytes(fish_original)

    result = run(script, 'bash-to-fish', environment=environment)
    assert b'Imported 2 entries' in result.stdout, result
    assert b'Skipped 1 entries' in result.stderr, result
    result = run('fish', '--no-config', '-c', 'builtin history search --null',
                 environment=dict(environment, fish_history='fish'))
    assert multiline in result.stdout.split(b'\0'), result
    assert b'legacy command' in result.stdout.split(b'\0'), result
    assert fish_original in fish_history.read_bytes()
    result = run(script, 'bash-to-fish', environment=environment)
    assert b'Imported 0 entries' in result.stdout, result

    other_bash_history = home / 'other.bash'
    result = run(script, 'fish-to-bash', '--bash-file', other_bash_history, environment=environment)
    assert b'Imported 3 entries' in result.stdout, result
    assert b'Skipped 1 entries' in result.stderr, result
    data = other_bash_history.read_bytes()
    assert data == b'#1\n' + bash_original + b'#1700000002\necho fish-only\n', data
    result = run(
        'bash', '--noprofile', '--norc', '-c',
        'HISTTIMEFORMAT="%F %T "; history -r "$1"; history -p "!-2"', 'bash', other_bash_history,
        environment=environment,
    )
    assert result.stdout == multiline + b'\n', result
    run(script, 'fish-to-bash', environment=environment)
    assert bash_history.read_bytes() == (bash_original + b'#1700000001\n same but private\n'
                                         b'#1700000002\necho fish-only\n')
    print('Shell history: both imports preserve multiline entries and timestamps without duplicates')


def check_archive(home, environment):
    history = home / 'data/fish/fish_history'
    directory = Path(f'{history}.d')
    entries = [b'- cmd: echo command-%d\n  when: %d\n' % (index, 1700000000 + index)
               for index in range(90_000)]
    entries[0] += b'  added_when: 1699999999\n  paths:\n    - some file\n'
    original = b''.join(entries)
    history.write_bytes(original)

    fd = os.open(history.parent, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        run(script, 'archive-fish', environment=environment)
        assert history.read_bytes() == original and not directory.exists()
    finally:
        os.close(fd)
    run(script, 'archive-fish', environment=environment)
    archive, = directory.glob('history-*.fish')
    assert archive.read_bytes() == b''.join(entries[:80_000])
    assert history.read_bytes() == b''.join(entries[80_000:])
    assert archive.stat().st_mode & 0o777 == 0o600
    assert directory.stat().st_mode & 0o777 == 0o700

    blocked_history = history.with_name('blocked_history')
    blocked_history.write_bytes(original)
    Path(f'{blocked_history}.d').symlink_to(home, target_is_directory=True)
    result = subprocess.run(
        [script, 'archive-fish', '--fish-file', blocked_history],
        env=environment, capture_output=True, timeout=15,
    )
    assert result.returncode != 0 and blocked_history.read_bytes() == original, result

    bash_history = home / '.histfile'
    bash_history.write_bytes(b'#1700000000\necho command-0\n#1700090000\necho command-90000\n')
    result = run(script, 'bash-to-fish', environment=environment)
    assert b'Imported 1 entries' in result.stdout, result
    assert b'echo command-90000\n' in history.read_bytes()
    assert b'echo command-0\n' not in history.read_bytes()
    result = run(script, 'archive-fish', environment=environment)
    assert not result.stderr, result
    assert list(directory.glob('history-*.fish')) == [archive]
    print('Shell history: locked rotation saves every archived record and imports respect archives')


def check_migration(home, environment):
    home.mkdir()
    environment = dict(environment, HOME=str(home), XDG_STATE_HOME=str(home / 'state'))
    source = home / '.histfile'
    archives = home / '.histfile.d'
    archives.mkdir()
    old_archive = archives / 'history-example.hist'
    old_archive.write_bytes(b'#1699999999\necho archived\n')
    source.write_bytes(b"#1700000000\nprintf '%s' 'first\nsecond'\n")
    target = home / 'state/bash/.histfile'
    archive = target.parent / '.histfile.d/history-example.hist'
    for _ in range(2):
        run(script, 'migrate-bash', environment=environment)
        assert target.read_bytes() == source.read_bytes()
        assert archive.read_bytes() == old_archive.read_bytes()
    assert target.stat().st_mode & 0o777 == 0o600
    assert archive.parent.stat().st_mode & 0o777 == 0o700

    fish_history = home / 'fish_history'
    fish_history.write_bytes(b'- cmd: echo fish import\n  when: 1700000001\n')
    run(script, 'fish-to-bash', '--fish-file', fish_history,
        environment=dict(environment, DOTFILES_SHELL_HISTORY=str(target)))
    changed_target = source.read_bytes() + b'#1700000001\necho fish import\n'
    assert target.read_bytes() == changed_target
    result = subprocess.run([script, 'migrate-bash'], env=environment,
                            capture_output=True, timeout=15)
    assert result.returncode != 0 and b'destination already contains different history' in result.stderr
    assert target.read_bytes() == changed_target
    assert b'fish import' not in source.read_bytes()
    print('Shell history: Bash migration copies archives and preserves existing history')


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(prefix='dotfiles-shell-history.') as directory:
        home = Path(directory)
        environment = {
            'HOME': directory, 'PATH': os.environ['PATH'],
            'XDG_DATA_HOME': str(home / 'data'), 'XDG_CONFIG_HOME': str(home / 'config'),
        }
        check_import(home, environment)
        check_archive(home, environment)
        check_migration(home / 'migration', environment)

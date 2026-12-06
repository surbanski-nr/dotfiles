#!/usr/bin/env python3

import argparse
from contextlib import contextmanager
from datetime import datetime, timezone
import fcntl
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
from tempfile import NamedTemporaryFile
from uuid import uuid4


FISH_ROTATE_AT = 90_000
FISH_KEEP = 10_000
FISH_HEADER = b'- cmd: '
FISH_RECORD = re.compile(rb'(?m)(?=^- cmd: )')
FISH_TIME = re.compile(rb'(?m)^  when: (-?[0-9]+)$')
FISH_ESCAPE = re.compile(rb'\\([\\n])')
# Readline also treats "#123 text" at the start of a line as a timestamp.
BASH_TIME = re.compile(rb'(?m)^#([0-9]+)[^\n]*(?:\n|$)')
# Linux filesystem types Fish skips when locking, from src/path.rs (path_remoteness).
FISH_REMOTE_FS = (
    b'5346414f 6b414653 73757245 47504653 564c 6969 7461636f 61636673 517b '
    b'fe534d42 ff534d42 1021997 19830326 13111a7 13111a8 65735546 a501fcf5'
).split()


def bash_entries(data):
    prefix, *entries = BASH_TIME.split(data)
    for command in prefix.split(b'\n'):
        if command:
            yield command, 0
    for timestamp, text in zip(entries[::2], entries[1::2]):
        command = text.removesuffix(b'\n')
        if command:
            yield command, int(timestamp)


def fish_records(data):
    if data and not data.startswith(FISH_HEADER):
        raise ValueError('expected Fish 2.0+ history format')
    return FISH_RECORD.split(data)[1:]


def fish_timestamp(record):
    timestamp = FISH_TIME.search(record)
    if not timestamp:
        raise ValueError('missing timestamp in Fish history')
    return int(timestamp[1])


def fish_entries(data):
    for record in fish_records(data):
        command = record.split(b'\n', 1)[0][len(FISH_HEADER):]
        command = FISH_ESCAPE.sub(lambda match: b'\n' if match[1] == b'n' else b'\\', command)
        yield command, fish_timestamp(record)


@contextmanager
def history_lock(path, fish):
    # Fish locks its parent directory, while dotfiles Bash uses HISTFILE.lock.
    if fish:
        fd = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
    else:
        fd = os.open(f'{path}.lock', os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield
    finally:
        os.close(fd)


def read_file(path, *, missing_ok=False):
    if missing_ok and not path.exists() and not path.is_symlink():
        return b''
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid() or info.st_nlink != 1:
        raise ValueError(f'expected an owned regular file with one link: {path}')
    return path.read_bytes()


def sync_dir(path):
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def replace_file(path, data):
    with NamedTemporaryFile(dir=path.parent, prefix='.history-', delete=False) as file:
        temporary = Path(file.name)
        try:
            file.write(data)
            file.flush()
            os.fsync(file.fileno())
            os.replace(temporary, path)
            sync_dir(path.parent)
        finally:
            temporary.unlink(missing_ok=True)


def save_fish(path, records):
    filesystem = subprocess.check_output(['stat', '-f', '-c', '%t', '--', path.parent], timeout=2)
    if filesystem.strip() in FISH_REMOTE_FS:
        raise ValueError(f'Fish does not lock history on this filesystem: {path.parent}')
    if len(records) >= FISH_ROTATE_AT:
        directory = Path(f'{path}.d')
        directory.mkdir(mode=0o700, exist_ok=True)
        info = directory.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid():
            raise ValueError(f'expected an owned archive directory: {directory}')
        directory.chmod(0o700)
        stamp = datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')
        archive = directory / f'history-{stamp}-{uuid4().hex}.fish'
        # Publish the older entries before replacing the live file.
        replace_file(archive, b''.join(records[:-FISH_KEEP]))
        sync_dir(path.parent)
        print(f'Archived {len(records) - FISH_KEEP} Fish entries in {archive}', file=sys.stderr)
        records = records[-FISH_KEEP:]
    replace_file(path, b''.join(records))


def archive_fish(path):
    if path.exists():
        with history_lock(path, fish=True):
            records = fish_records(read_file(path, missing_ok=True))
            if len(records) >= FISH_ROTATE_AT:
                save_fish(path, records)


def converted_entries(incoming, seen, into_fish):
    converted = []
    skipped = 0
    for command, timestamp in reversed(incoming):
        if command in seen:
            continue
        seen.add(command)
        # Fish trims leading whitespace and Bash treats timestamp-like lines as delimiters.
        if b'\0' in command or (into_fish and command.startswith((b' ', b'\t', b'\r', b'\v', b'\f'))):
            skipped += 1
        elif into_fish:
            escaped = command.replace(b'\\', b'\\\\').replace(b'\n', b'\\n')
            converted.append(FISH_HEADER + escaped + b'\n  when: %d\n' % timestamp)
        elif BASH_TIME.search(command):
            skipped += 1
        else:
            converted.append(b'#%d\n' % max(1, timestamp) + command + b'\n')
    return list(reversed(converted)), skipped


def merge(source, target, into_fish):
    if source.resolve() == target.resolve():
        raise ValueError('source and target must be different files')
    read_source, read_target = (bash_entries, fish_entries) if into_fish else (fish_entries, bash_entries)
    with history_lock(source, fish=not into_fish):
        source_file = source.resolve() if into_fish else source
        incoming = list(read_source(read_file(source_file)))

    target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with history_lock(target, fish=into_fish):
        path = target if into_fish else target.resolve()
        data = read_file(path, missing_ok=True)
        seen = {command for command, _ in read_target(data)}
        extension = 'fish' if into_fish else 'hist'
        for archive in Path(f'{target}.d').glob(f'history-*.{extension}'):
            seen.update(command for command, _ in read_target(read_file(archive)))
        added, skipped = converted_entries(incoming, seen, into_fish)
        if added:
            if data and not data.endswith(b'\n'):
                data += b'\n'
            if into_fish:
                records = fish_records(data) + added
                save_fish(path, sorted(records, key=fish_timestamp))
            else:
                replace_file(path, data + b''.join(added))

    print(f'Imported {len(added)} entries into {target}')
    if skipped:
        print(f'Skipped {skipped} entries that the destination format cannot represent', file=sys.stderr)


def default_fish_file():
    name = os.environ.get('fish_history', 'fish')
    if not re.fullmatch(r'\w+', name):
        raise ValueError('fish_history must name an enabled Fish history session')
    data_home = Path(os.environ.get('XDG_DATA_HOME') or Path.home() / '.local/share')
    return data_home / 'fish' / f'{name}_history'


def main():
    parser = argparse.ArgumentParser(description='Archive Fish history or import saved shell history.')
    parser.add_argument('action', choices=('bash-to-fish', 'fish-to-bash', 'archive-fish'))
    parser.add_argument('--bash-file', type=Path, help='Bash history file (default: $HISTFILE or ~/.histfile)')
    parser.add_argument('--fish-file', type=Path, help='Fish history file (default: current Fish history name)')
    args = parser.parse_args()
    try:
        fish = (args.fish_file or default_fish_file()).expanduser()
        if args.action == 'archive-fish':
            archive_fish(fish)
        else:
            bash = (args.bash_file or Path(os.environ.get('HISTFILE') or Path.home() / '.histfile')).expanduser()
            if args.action == 'bash-to-fish':
                merge(bash, fish, into_fish=True)
            else:
                merge(fish, bash, into_fish=False)
    except BlockingIOError:
        if args.action == 'archive-fish':
            return 0  # Another shell is writing. A later prompt checks again.
        print('shell-history.py: history lock is busy, retry the import', file=sys.stderr)
        return 1
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f'shell-history.py: {error}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())

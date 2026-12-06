#!/usr/bin/env bash

set -euo pipefail

test "$(id -u)" = "$DOTFILES_UID"
test "$(id -g)" = "$DOTFILES_GID"
test "$(getent passwd devcontainer | cut -d: -f7)" = "$SHELL"

shell_home=$(mktemp -d /tmp/dotfiles-shell.XXXXXX)
socket=$shell_home/tmux.socket
result=$shell_home/result

cleanup() {
  tmux -S "$socket" kill-server >/dev/null 2>&1 || true
  find "$shell_home" -depth -delete
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

unset TMUX
export DOTFILES_IGNORE_USER_BIN=1
mkdir -p "$shell_home/mason/bin" "$shell_home/mason/packages/ansible-lint/venv/bin"
export PATH="$shell_home/mason/bin:$shell_home/mason/packages/ansible-lint/venv/bin:$PATH"
tmux -S "$socket" new-session -d -s shell -c "$HOME"
# Run the configured directory alias in the interactive shell.
# shellcheck disable=SC2016
printf -v command '..; env > %q; printf "%%s\\n" "$SHELL" "$DOTFILES" "$PWD" > %q' "$shell_home/environment" "$result"
tmux -S "$socket" send-keys -t shell "$command" Enter
deadline=$((SECONDS + 20))
until [[ -f $result ]] && [[ $(wc -l <"$result") == 3 ]]; do
  if ((SECONDS >= deadline)); then
    tmux -S "$socket" capture-pane -p -t shell >&2
    printf 'devcontainer-shell: login shell did not complete the probe\n' >&2
    exit 1
  fi
  sleep 0.1
done

mapfile -t values <"$result"
test "${values[0]}" = "$SHELL"
test "${values[1]}" = /opt/dotfiles
test "${values[2]}" = "$(dirname "$HOME")"
if grep -Eq '^PATH=.*/mason/' "$shell_home/environment"; then
  printf 'devcontainer-shell: login shell retained a Mason path\n' >&2
  exit 1
fi
pane_pid=$(tmux -S "$socket" display-message -p -t shell '#{pane_pid}')
test "$(readlink -f "/proc/$pane_pid/exe")" = "$(readlink -f "$SHELL")"
printf 'devcontainer-shell: UID=%s GID=%s login=%s passed\n' \
  "$DOTFILES_UID" "$DOTFILES_GID" "$SHELL"

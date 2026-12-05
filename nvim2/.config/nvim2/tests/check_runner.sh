#!/usr/bin/env bash

set -euo pipefail

unset VIRTUAL_ENV
# User overrides live in HOME/bin; automated checks opt out.
if [[ ${DOTFILES_IGNORE_USER_BIN:-} == 1 ]]; then
  IFS=: read -r -a path_entries <<<"$PATH"
  clean_path=
  for entry in "${path_entries[@]}"; do
    if [[ -z $entry || $entry == "$HOME/bin" ]]; then
      continue
    fi
    clean_path+=${clean_path:+:}$entry
  done
  export PATH=$clean_path
  unset path_entries entry clean_path
fi

config_dir=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
xdg_config_home=$(dirname -- "$config_dir")
app_name=$(basename -- "$config_dir")
# Cold language servers and Go debug builds need room on small development VMs.
timeout_seconds=${NVIM2_CHECK_TIMEOUT_SECONDS:-120}
runs=${NVIM2_BENCHMARK_RUNS:-5}

if [[ ! -v DOTFILES_LAUNCHER_XDG_CONFIG_HOME_SET ]]; then
  if [[ -v XDG_CONFIG_HOME ]]; then
    export DOTFILES_LAUNCHER_XDG_CONFIG_HOME_SET=1
    export DOTFILES_LAUNCHER_XDG_CONFIG_HOME=$XDG_CONFIG_HOME
  else
    export DOTFILES_LAUNCHER_XDG_CONFIG_HOME_SET=0
  fi
fi

if ! [[ $runs =~ ^[1-9][0-9]*$ ]]; then
  printf 'NVIM2_BENCHMARK_RUNS must be a positive integer\n' >&2
  exit 2
fi
if [[ -n ${NVIM2_MAX_STARTUP_MS:-} ]] && ! [[ $NVIM2_MAX_STARTUP_MS =~ ^[0-9]+([.][0-9]+)?$ ]]; then
  printf 'NVIM2_MAX_STARTUP_MS must be a positive number\n' >&2
  exit 2
fi

test_files=(
  dependency_checks.lua
  tool_selection_checks.lua
  path_checks.lua
  feature_checks.lua
  context_checks.lua
  formatting_checks.lua
  pair_checks.lua
  snippet_checks.lua
  smoke.lua
  buffer_checks.lua
  editing_checks.lua
  git_checks.lua
  language_checks.lua
  go_checks.lua
  go_lint_checks.lua
  debug_checks.lua
  go_debug_checks.lua
)

for test_file in "${test_files[@]}"; do
  lua_check=$(
    cat <<LUA
local ok, message = xpcall(function()
  dofile(vim.fn.stdpath('config') .. '/tests/$test_file')
end, debug.traceback)

if not ok then
  vim.api.nvim_err_writeln(message)
  vim.cmd('cquit 1')
end
LUA
  )
  timeout --signal=TERM --kill-after=10s "$timeout_seconds" env \
    XDG_CONFIG_HOME="$xdg_config_home" \
    NVIM_APPNAME="$app_name" \
    NVIM2_CHECK_TOOLS="${NVIM2_CHECK_TOOLS:-1}" \
    nvim --headless "+lua $lua_check"
done

temporary_dir=$(mktemp -d)
trap 'rm -r -- "$temporary_dir"' EXIT
times_file="$temporary_dir/times"

for ((run = 1; run <= runs; run++)); do
  startup_log="$temporary_dir/startup-$run.log"
  timeout --signal=TERM --kill-after=10s "$timeout_seconds" env \
    XDG_CONFIG_HOME="$xdg_config_home" \
    NVIM_APPNAME="$app_name" \
    nvim --headless --startuptime "$startup_log" '+qa!'
  awk '
    /NVIM STARTED/ { value = $1 }
    END {
      if (value == "") {
        exit 1
      }
      print value
    }
  ' "$startup_log" >>"$times_file"
done

minimum=$(sort -n "$times_file" | awk 'NR == 1 { print; exit }')
median_position=$(( (runs + 1) / 2 ))
median=$(sort -n "$times_file" | awk -v position="$median_position" 'NR == position { print; exit }')
maximum=$(sort -nr "$times_file" | awk 'NR == 1 { print; exit }')
printf 'Nvim2 startup: median %s ms, min %s ms, max %s ms (%d runs)\n' "$median" "$minimum" "$maximum" "$runs"

if [[ -n ${NVIM2_STARTUP_LOG:-} ]]; then
  cp -- "$startup_log" "$NVIM2_STARTUP_LOG"
  printf 'Last startup profile: %s\n' "$NVIM2_STARTUP_LOG"
fi

if [[ -n ${NVIM2_MAX_STARTUP_MS:-} ]] &&
  ! awk -v measured="$median" -v limit="$NVIM2_MAX_STARTUP_MS" \
    'BEGIN { exit !(measured <= limit) }'; then
  printf 'Nvim2 startup median %s ms exceeds limit %s ms\n' "$median" "$NVIM2_MAX_STARTUP_MS" >&2
  exit 1
fi

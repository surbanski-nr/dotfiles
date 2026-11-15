#!/usr/bin/env bash

set -euo pipefail

repo_dir=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
test_root=$(mktemp -d)
fixture_bin=$repo_dir/tests/fixtures/scripts

cleanup() {
  find "$test_root" -depth -delete
}
trap cleanup EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

assert_status() {
  [[ $status -eq $1 ]] ||
    fail "$2: expected status $1, got $status; output: $output"
}

assert_contains() {
  [[ $1 == *"$2"* ]] || fail "$3: missing '$2' in: $1"
}

run_command() {
  set +e
  output=$("$@" 2>&1)
  status=$?
  set -e
}

run_command "$repo_dir/scripts/color-contrast" '#008080' '#ffffff'
assert_status 0 'color-contrast teal against white'
assert_contains "$output" '#008080    4.77:1' 'color-contrast WCAG ratio'
assert_contains "$output" 'pass fail pass' 'color-contrast WCAG levels'
assert_contains "$output" '7.0+        AAA normal text; very strong' \
  'color-contrast WCAG guide'

run_command "$repo_dir/scripts/color-contrast" --shades 2 '#008080' '#ffffff'
assert_status 0 'color-contrast shade generation'
assert_contains "$output" '#002B2B' 'color-contrast darker shade'
assert_contains "$output" '#55AAAA' 'color-contrast lighter shade'

run_command "$repo_dir/scripts/color-contrast" '#GG0000' '#ffffff'
[[ $status -ne 0 ]] || fail 'color-contrast accepted an invalid color'
assert_contains "$output" 'expected #RRGGBB' 'color-contrast invalid color error'

run_in() {
  local directory=$1
  shift

  set +e
  output=$(cd "$directory" && "$@" 2>&1)
  status=$?
  set -e
}

init_remote() {
  local root=$1
  local branch=$2

  seed=$root/seed
  origin=$root/origin.git
  work=$root/work
  mkdir -p "$root"
  git init -q -b "$branch" "$seed"
  git -C "$seed" config user.name fixture
  git -C "$seed" config user.email fixture@example.invalid
  printf 'initial\n' >"$seed/conflict"
  git -C "$seed" add conflict
  git -C "$seed" commit -qm initial
  git clone -q --bare "$seed" "$origin"
  git -C "$origin" symbolic-ref HEAD "refs/heads/$branch"
  git clone -q "$origin" "$work"
  git -C "$work" config user.name fixture
  git -C "$work" config user.email fixture@example.invalid
}

git_root=$test_root/git-main
init_remote "$git_root" main
git -C "$work" switch -qc feature
printf 'uncommitted\n' >"$work/local-change"
run_in "$work" "$repo_dir/scripts/m"
assert_status 0 'm origin/HEAD branch'
[[ $(git -C "$work" branch --show-current) == main ]] ||
  fail 'm did not select origin/HEAD main branch'
[[ $(<"$work/local-change") == uncommitted ]] ||
  fail 'm did not preserve an uncommitted file'

git_root=$test_root/git-master
init_remote "$git_root" master
git -C "$work" update-ref -d refs/remotes/origin/HEAD
git -C "$work" switch -qc topic
run_in "$work" "$repo_dir/scripts/m"
assert_status 0 'm master fallback'
[[ $(git -C "$work" branch --show-current) == master ]] ||
  fail 'm did not use the master fallback'

git_root=$test_root/git-obstructed
init_remote "$git_root" main
git -C "$work" switch -qc topic
printf 'topic\n' >"$work/conflict"
git -C "$work" commit -qam topic
printf 'dirty\n' >"$work/conflict"
run_in "$work" "$repo_dir/scripts/m"
[[ $status -ne 0 ]] || fail 'm ignored an obstructed branch switch'
[[ $(git -C "$work" branch --show-current) == topic ]] ||
  fail 'm continued after an obstructed branch switch'
[[ $(<"$work/conflict") == dirty ]] || fail 'm changed an obstructed work tree'

git_root=$test_root/git-diverged
init_remote "$git_root" main
printf 'local\n' >>"$work/conflict"
git -C "$work" commit -qam local
updater=$git_root/updater
git clone -q "$origin" "$updater"
git -C "$updater" config user.name fixture
git -C "$updater" config user.email fixture@example.invalid
printf 'remote\n' >>"$updater/conflict"
git -C "$updater" commit -qam remote
git -C "$updater" push -q origin main
run_in "$work" "$repo_dir/scripts/m"
[[ $status -ne 0 ]] || fail 'm accepted a divergent pull'

git_root=$test_root/git-pull-failure
init_remote "$git_root" main
git -C "$work" remote set-url origin "$git_root/missing.git"
run_in "$work" "$repo_dir/scripts/m"
[[ $status -ne 0 ]] || fail 'm hid a pull failure'

home_dir=$test_root/'home with spaces'
xdg_dir=$test_root/xdg
mkdir -p "$home_dir" "$xdg_dir"
command_log=$test_root/kubectl.log
context_file=$home_dir/kube-backup-contexts.txt
printf ' # comment\r\n prod context \r\nprod context\nempty\nliteral ; touch injected' >"$context_file"
context_before=$(sha256sum "$context_file")
run_in "$test_root" env HOME="$home_dir" XDG_CONFIG_HOME="$xdg_dir" \
  PATH="$fixture_bin:$PATH" TEST_COMMAND_LOG="$command_log" \
  "$repo_dir/scripts/checkbackups"
assert_status 0 'checkbackups valid contexts'
assert_contains "$output" $'two\tfailed backup\tFailed' 'checkbackups structured status'
assert_contains "$output" 'No unfinished or failed backups.' 'checkbackups empty result'
[[ $(sha256sum "$context_file") == "$context_before" ]] ||
  fail 'checkbackups changed its context file'
[[ ! -e $test_root/injected ]] || fail 'checkbackups evaluated a context entry'
[[ $(grep -Fxc $'ARG\tprod context' "$command_log") -eq 1 ]] ||
  fail 'checkbackups did not deduplicate a literal context'
[[ $(grep -Fxc $'ARG\tliteral ; touch injected' "$command_log") -eq 1 ]] ||
  fail 'checkbackups changed a literal context value'
[[ ! -e $xdg_dir/kube-backup-contexts.txt ]] ||
  fail 'checkbackups created an XDG context file'

printf 'prod context\nbad\n' >"$context_file"
run_command env HOME="$home_dir" PATH="$fixture_bin:$PATH" \
  "$repo_dir/scripts/checkbackups"
[[ $status -ne 0 ]] || fail 'checkbackups hid a mixed API failure'
assert_contains "$output" 'failed backup' 'checkbackups lost successful context output'
assert_contains "$output" 'failed to query context: bad' 'checkbackups context error'

printf '# only a comment\n  \r\n' >"$context_file"
run_command env HOME="$home_dir" PATH="$fixture_bin:$PATH" \
  "$repo_dir/scripts/checkbackups"
[[ $status -ne 0 ]] || fail 'checkbackups accepted an effectively empty list'
assert_contains "$output" "$context_file" 'checkbackups empty-list path'
rm "$context_file"
run_command env HOME="$home_dir" PATH="$fixture_bin:$PATH" \
  "$repo_dir/scripts/checkbackups"
[[ $status -ne 0 ]] || fail 'checkbackups accepted a missing list'

prefix_file=$home_dir/kube-log-prefixes.txt
printf '# prefixes\r\n api \r\napi-good\napi' >"$prefix_file"
prefix_before=$(sha256sum "$prefix_file")
dump_dir=$test_root/dump
mkdir "$dump_dir"
: >"$command_log"
run_in "$dump_dir" env HOME="$home_dir" XDG_CONFIG_HOME="$xdg_dir" \
  PATH="$fixture_bin:$PATH" TEST_COMMAND_LOG="$command_log" \
  "$repo_dir/scripts/dumplogs" 15m
[[ $status -ne 0 ]] || fail 'dumplogs hid a partial log failure'
assert_contains "$output" 'Logs for api-good-1 saved' 'dumplogs successful save'
assert_contains "$output" 'failed to download logs for pod: api-bad-2' \
  'dumplogs per-pod failure'
log_dir=$(find "$dump_dir" -maxdepth 1 -type d -name '*_kubernetes-logs' -print)
[[ -n $log_dir ]] || fail 'dumplogs did not create its neutral output directory'
[[ $(find "$log_dir" -type f -name '*api-good-1.log' | wc -l) -eq 1 ]] ||
  fail 'dumplogs did not retain the successful log'
[[ $(find "$log_dir" -type f -name '*api-bad-2.log' | wc -l) -eq 0 ]] ||
  fail 'dumplogs promoted a failed log'
[[ $(find "$log_dir" -type f -name '.*' | wc -l) -eq 0 ]] ||
  fail 'dumplogs left a temporary log'
[[ $(grep -Fxc $'ARG\t--since=15m' "$command_log") -eq 2 ]] ||
  fail 'dumplogs did not forward --since to each matched pod'
[[ $(grep -Fxc $'ARG\tget' "$command_log") -eq 1 ]] ||
  fail 'dumplogs fetched the pod inventory more than once'
[[ $(sha256sum "$prefix_file") == "$prefix_before" ]] ||
  fail 'dumplogs changed its prefix file'
[[ ! -e $xdg_dir/kube-log-prefixes.txt ]] ||
  fail 'dumplogs created an XDG prefix file'

no_match_dir=$test_root/no-match
mkdir "$no_match_dir"
printf 'api\n' >"$prefix_file"
run_in "$no_match_dir" env HOME="$home_dir" PATH="$fixture_bin:$PATH" \
  TEST_KUBECTL_SCENARIO=no-pod-match "$repo_dir/scripts/dumplogs"
assert_status 0 'dumplogs no matches'
assert_contains "$output" 'No pods matched' 'dumplogs no-match message'
[[ -z $(find "$no_match_dir" -mindepth 1 -print -quit) ]] ||
  fail 'dumplogs created output for zero matches'

run_command env HOME="$home_dir" PATH="$fixture_bin:$PATH" \
  TEST_KUBECTL_SCENARIO=pod-list-fail "$repo_dir/scripts/dumplogs"
[[ $status -ne 0 ]] || fail 'dumplogs hid a pod-list failure'
rm "$prefix_file"
run_command env HOME="$home_dir" PATH="$fixture_bin:$PATH" \
  "$repo_dir/scripts/dumplogs"
[[ $status -ne 0 ]] || fail 'dumplogs accepted a missing prefix list'

run_command env PATH="$fixture_bin:$PATH" TEST_KUBECTL_SCENARIO=nodes-empty \
  "$repo_dir/scripts/findpodsonnodepool" 'pool=empty value'
assert_status 0 'findpodsonnodepool empty result'
assert_contains "$output" 'No nodes found' 'findpodsonnodepool empty message'
run_command env PATH="$fixture_bin:$PATH" TEST_KUBECTL_SCENARIO=nodes-fail \
  "$repo_dir/scripts/findpodsonnodepool" pool=broken
[[ $status -ne 0 ]] || fail 'findpodsonnodepool hid node-list failure'
run_command env PATH="$fixture_bin:$PATH" TEST_KUBECTL_SCENARIO=node-pods-fail \
  "$repo_dir/scripts/findpodsonnodepool" pool=workers
[[ $status -ne 0 ]] || fail 'findpodsonnodepool hid a per-node failure'
assert_contains "$output" 'fixture pod output' 'findpodsonnodepool successful node'
assert_contains "$output" 'failed to list pods on node: node-b' \
  'findpodsonnodepool failed node'

run_command env PATH="$fixture_bin:$PATH" "$repo_dir/scripts/curr"
assert_status 0 'curr named namespace'
assert_contains "$output" 'Current context:   fixture-context' 'curr context'
assert_contains "$output" 'Current namespace: fixture-namespace' 'curr namespace'
run_command env PATH="$fixture_bin:$PATH" TEST_KUBECTL_SCENARIO=curr-default \
  "$repo_dir/scripts/curr"
assert_status 0 'curr default namespace'
assert_contains "$output" 'Current namespace: default' 'curr default output'
run_command env PATH="$fixture_bin:$PATH" TEST_KUBECTL_SCENARIO=curr-context-fail \
  "$repo_dir/scripts/curr"
[[ $status -ne 0 ]] || fail 'curr hid current-context failure'
run_command env PATH="$fixture_bin:$PATH" TEST_KUBECTL_SCENARIO=curr-namespace-fail \
  "$repo_dir/scripts/curr"
[[ $status -ne 0 ]] || fail 'curr hid namespace failure'

run_command env PATH="$fixture_bin:$PATH" TEST_PSQL_OUTPUT= \
  "$repo_dir/scripts/postgres-db-list"
[[ $status -ne 0 ]] || fail 'postgres-db-list accepted missing query output'
assert_contains "$output" 'database query returned no output' 'postgres-db-list empty result error'
run_command env PATH="$fixture_bin:$PATH" TEST_PSQL_FAIL=1 \
  "$repo_dir/scripts/postgres-db-list"
[[ $status -ne 0 ]] || fail 'postgres-db-list hid a query failure'
assert_contains "$output" 'database query failed' 'postgres-db-list query error'

notes_root=$test_root/'notes with spaces'
mkdir -p "$notes_root"
nvim_log=$test_root/nvim.log
run_command env PATH="$fixture_bin:$PATH" NOTES="$notes_root" \
  SECOND_BRAIN="$test_root/wrong-notes" TEST_COMMAND_LOG="$nvim_log" \
  "$repo_dir/scripts/day"
assert_status 0 'day creates a note'
note=$notes_root/periodic-notes/daily-notes/2026-09-26.md
[[ -f $note ]] || fail 'day did not create the daily note under NOTES'
expected_note=$test_root/expected-note
cat >"$expected_note" <<'EOF'
# 2026-09-26

[[2026-09-25]] - [[2026-09-27]]

## Intention

What do I want to achieve today and tomorrow?

## Tracking

- [ ] Something to track

## Log
EOF
cmp "$expected_note" "$note" || fail 'day created unexpected note content'
grep -Fx 'NVIM_APPNAME=nvim2' "$nvim_log" >/dev/null ||
  fail 'day did not select Nvim2'
grep -Fx $'ARG\t+normal Gzzo' "$nvim_log" >/dev/null ||
  fail 'day did not open at the end of the note'

printf 'existing bytes without newline' >"$note"
cp "$note" "$test_root/note-before"
run_command env PATH="$fixture_bin:$PATH" NOTES="$notes_root" \
  TEST_COMMAND_LOG="$nvim_log" "$repo_dir/scripts/day"
assert_status 0 'day opens an existing note'
cmp "$test_root/note-before" "$note" || fail 'day overwrote an existing note'

compat_root=$test_root/compat-notes
mkdir "$compat_root"
run_command env -u NOTES PATH="$fixture_bin:$PATH" SECOND_BRAIN="$compat_root" \
  "$repo_dir/scripts/day"
assert_status 0 'day SECOND_BRAIN compatibility'
[[ -f $compat_root/periodic-notes/daily-notes/2026-09-26.md ]] ||
  fail 'day ignored SECOND_BRAIN compatibility'

run_command env -u NOTES -u SECOND_BRAIN PATH="$fixture_bin:$PATH" \
  "$repo_dir/scripts/day"
[[ $status -ne 0 ]] || fail 'day accepted missing notes configuration'

failure_root=$test_root/failing-editor
mkdir "$failure_root"
run_command env PATH="$fixture_bin:$PATH" NOTES="$failure_root" TEST_NVIM_FAIL=1 \
  "$repo_dir/scripts/day"
assert_status 53 'day editor failure'
[[ -f $failure_root/periodic-notes/daily-notes/2026-09-26.md ]] ||
  fail 'day removed a safely created note after editor failure'

unsafe_root=$test_root/unsafe-note
mkdir -p "$unsafe_root/periodic-notes/daily-notes"
printf 'target\n' >"$unsafe_root/target"
ln -s "$unsafe_root/target" \
  "$unsafe_root/periodic-notes/daily-notes/2026-09-26.md"
run_command env PATH="$fixture_bin:$PATH" NOTES="$unsafe_root" \
  "$repo_dir/scripts/day"
[[ $status -ne 0 ]] || fail 'day accepted a symlink note target'
[[ $(<"$unsafe_root/target") == target ]] || fail 'day changed a symlink target'

run_command env PATH="$fixture_bin:$PATH" TEST_WEEK=08 "$repo_dir/scripts/week"
assert_status 0 'week 08'
[[ $output == 'Current week is: 08' ]] || fail 'week did not preserve leading zero 08'
run_command env PATH="$fixture_bin:$PATH" TEST_WEEK=09 "$repo_dir/scripts/week"
assert_status 0 'week 09'
[[ $output == 'Current week is: 09' ]] || fail 'week did not preserve leading zero 09'

reconcile_home=$test_root/reconcile-home
mkdir "$reconcile_home"
printf 'context bytes' >"$reconcile_home/kube-backup-contexts.txt"
printf 'prefix bytes' >"$reconcile_home/kube-log-prefixes.txt"
cp "$reconcile_home/kube-backup-contexts.txt" "$test_root/context-before"
cp "$reconcile_home/kube-log-prefixes.txt" "$test_root/prefix-before"
run_in "$repo_dir" ./bstow -t "$reconcile_home" stow bash
assert_status 0 'bstow reconciliation with local kube inputs'
cmp "$test_root/context-before" "$reconcile_home/kube-backup-contexts.txt" ||
  fail 'bstow changed kube-backup-contexts.txt'
cmp "$test_root/prefix-before" "$reconcile_home/kube-log-prefixes.txt" ||
  fail 'bstow changed kube-log-prefixes.txt'

task_executable=${VALIDATION_TOOLS_DIR:-$repo_dir/bin}/task
compose_bin=$test_root/compose-bin
compose_socket=$test_root/docker.sock
# Socket metadata is enough for these mocked Compose lifecycle checks.
: >"$compose_socket"
mkdir "$compose_bin"
cat >"$compose_bin/docker" <<'BASH'
#!/usr/bin/env bash
set -euo pipefail
[[ $1 == compose ]]
[[ $2 == --file ]]
[[ $3 == compose.yaml || $3 == compose.test.yaml ]]
operation=$4
if [[ $operation == up || $operation == run ]]; then
  if [[ $operation == run && $3 == compose.test.yaml ]]; then
    # Compose 2.26 reads run's pull policy from the service configuration.
    [[ " ${*:5} " != *' --pull '* ]]
    [[ $(awk '$1 == "pull_policy:" { print $2 }' "$3") == never ]]
  elif [[ " ${*:5} " != *' --pull never '* ]]; then
    printf 'Compose must use the locally built development image\n' >&2
    exit 1
  fi
fi
if [[ $operation == exec ]]; then
  if [[ $3 == compose.yaml ]]; then
    [[ $# == 10 && ${*:5:5} == '--user devcontainer dev sh -c' &&
      ${10} == 'exec "$SHELL" --login' ]]
  else
    [[ ${*:5} == '-T --user devcontainer dev '* ]]
    [[ ${*:5} == *'/opt/dotfiles/tests/container_tools_runner.sh'* ]]
  fi
fi
printf '%s:%s\n' "$3" "$operation" >>"$TEST_COMPOSE_LOG"
if [[ $operation == "$TEST_COMPOSE_FAILURE" ]]; then
  exit 73
fi
BASH
chmod 0755 "$compose_bin/docker"
for task_name in devcontainer test:devcontainer; do
  compose_file=compose.yaml
  failures=(none build up exec)
  if [[ $task_name == test:devcontainer ]]; then
    compose_file=compose.test.yaml
    failures=(none build run up exec)
  fi
  for failure in "${failures[@]}"; do
    compose_log=$test_root/compose-$task_name-$failure.log
    run_command env PATH="$compose_bin:$PATH" TEST_COMPOSE_LOG="$compose_log" \
      DOTFILES_DOCKER_SOCKET="$compose_socket" TEST_COMPOSE_FAILURE="$failure" \
      "$task_executable" --dir "$repo_dir" \
      --silent --exit-code "$task_name"
    expected_status=73
    expected_operations=$compose_file:build
    if [[ $failure != build ]]; then
      if [[ $task_name == test:devcontainer ]]; then
        expected_operations+=$'\n'$compose_file:run
        if [[ $failure != run ]]; then
          for _ in 1 2 3; do
            expected_operations+=$'\n'$compose_file:run
          done
        fi
      fi
      if [[ $failure != run ]]; then
        expected_operations+=$'\n'$compose_file:up
      fi
    fi
    if [[ $failure != build && $failure != run && $failure != up ]]; then
      expected_operations+=$'\n'$compose_file:exec
    fi
    if [[ $task_name == test:devcontainer ]]; then
      expected_operations+=$'\n'$compose_file:down
    fi
    if [[ $failure == none ]]; then
      expected_status=0
    fi
    assert_status "$expected_status" "$task_name failure at $failure"
    [[ $(<"$compose_log") == "$expected_operations" ]] ||
      fail "$task_name used the wrong Compose lifecycle after $failure"
  done
done

task_fixture=$test_root/task-fixture
mkdir -p "$task_fixture/scripts"
cp "$repo_dir/Taskfile.yml" "$repo_dir/compose.test.yaml" "$task_fixture/"
cat >"$task_fixture/scripts/dotfiles-release-ci" <<'BASH'
#!/usr/bin/env bash
set -euo pipefail
[[ $1 == test && $2 == "$PWD" ]]
printf '%s\n' "$3" >"$TEST_OFFLINE_LOG"
BASH
compose_log=$test_root/compose-all.log
offline_log=$test_root/offline-alias.log
run_command env PATH="$compose_bin:$PATH" TEST_COMPOSE_LOG="$compose_log" \
  DOTFILES_DOCKER_SOCKET="$compose_socket" \
  TEST_OFFLINE_LOG="$offline_log" TEST_COMPOSE_FAILURE=none \
  "$task_executable" --dir "$task_fixture" --silent --exit-code test -- ubuntu2404
assert_status 0 'test aggregate'
[[ $(<"$offline_log") == ubuntu2404 ]] || fail 'test did not forward the offline platform alias'
expected_operations='compose.test.yaml:build
compose.test.yaml:run
compose.test.yaml:run
compose.test.yaml:run
compose.test.yaml:run
compose.test.yaml:up
compose.test.yaml:exec
compose.test.yaml:down'
[[ $(<"$compose_log") == "$expected_operations" ]] ||
  fail 'test did not qualify the image independently of the development container'

printf 'Script tests passed\n'

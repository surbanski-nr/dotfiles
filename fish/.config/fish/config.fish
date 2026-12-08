# Type `cd ~/wo` and press **Tab** to complete a path, or type `git log --` and
# press **Tab** to see available options and descriptions. In the completion
# menu, use **Tab** to move forward, **Shift+Tab** to move back or start searching,
# and the **arrow keys** to navigate. **Esc** cancels the selection and closes
# the menu. Accept a gray autosuggestion with **Right Arrow**, take just the
# next word with **Alt+Right Arrow**, or keep typing to ignore it.
# To complete hidden files or directories, type the leading dot before Tab,
# for example `cd ~/.` or `cat path/to/.`.

status is-interactive; or return

set -g fish_greeting

set -l source_dir (path dirname (path resolve (status filename)))
if test -z "$DOTFILES"; or test "$DOTFILES" = "$DOTFILES_AUTO_ROOT"
    set -gx DOTFILES (path resolve "$source_dir/../../..")
    set -gx DOTFILES_AUTO_ROOT "$DOTFILES"
else
    set -e DOTFILES_AUTO_ROOT
end

test -n "$XDG_CONFIG_HOME"; or set -gx XDG_CONFIG_HOME "$HOME/.config"
test -n "$GITUSER"; or set -gx GITUSER surbanski
test -n "$GHREPOS"; or set -gx GHREPOS "$HOME/github.com/$GITUSER"
test -n "$LAB"; or set -gx LAB "$GHREPOS/lab"
test -n "$NOTES"; or set -gx NOTES "$GHREPOS/notes-md"
test -n "$WORK"; or set -gx WORK "$HOME/work"
test -n "$NVIM_APPNAME"; or set -gx NVIM_APPNAME nvim2
set -gx GOPRIVATE "github.com/$GITUSER/*,gitlab.com/$GITUSER/*"
set -gx VIRTUAL_ENV_DISABLE_PROMPT 1
set -gx EDITOR vi
set -gx VISUAL vi
set -gx GIT_EDITOR vi

set -l mise_data "$MISE_DATA_DIR"
test -n "$mise_data"; or set mise_data "$HOME/.local/share/mise"
set -l release_store "$DOTFILES_RELEASE_ROOT"
test -n "$release_store"; or set release_store "$HOME/dotfiles-releases"
set -l preferred_paths "$release_store/current/bin" "$HOME/.asdf/shims" \
    "$HOME/.krew/bin" "$DOTFILES/scripts" "$HOME/.local/bin" "$mise_data/shims"
if test -n "$MISE_SYSTEM_DATA_DIR"
    set -a preferred_paths "$MISE_SYSTEM_DATA_DIR/shims"
end
if test "$NVIM2_TOOL_PROVIDER" = mise
    # Drop tool paths inherited from a Mason session.
    set -l clean_path
    for entry in $PATH
        if string match -rq '/mason/(bin|packages/ansible-lint/venv/bin)/*$' -- "$entry"
            continue
        end
        set -a clean_path "$entry"
    end
    set -gx PATH $clean_path
else
    set -a preferred_paths "$HOME/.local/share/nvim2/mason/bin"
end
if test "$DOTFILES_IGNORE_USER_BIN" = 1
    set -l user_bin (contains --index -- "$HOME/bin" $PATH)
    if set -q user_bin[1]
        set -e PATH[$user_bin]
    end
else
    set -p preferred_paths "$HOME/bin"
end
if test -n "$VIRTUAL_ENV"
    set -p preferred_paths "$VIRTUAL_ENV/bin"
end
fish_add_path --path --move $preferred_paths

if test -n "$SSH_AUTH_SOCK"; and not test -S "$SSH_AUTH_SOCK"
    printf 'dotfiles: SSH_AUTH_SOCK is not a socket: %s\n' "$SSH_AUTH_SOCK" >&2
    set -e SSH_AUTH_SOCK SSH_AGENT_PID
end
for browser in google-chrome wslview xdg-open
    if command -q $browser
        set -gx BROWSER $browser
        break
    end
end

alias ls 'ls --color=auto'
alias grep 'grep --color=auto'
alias ll 'ls -alF'
alias la 'ls -A'
alias l 'ls -CF'
alias last 'find . -type f -not -path "*/.*" -exec ls -lrt {} +'
alias mkdir 'mkdir -p'
alias .. 'cd ..'
alias cdnotes 'cd "$NOTES"'
alias cdlab 'cd "$LAB"'
alias cddot 'cd "$DOTFILES"'
alias cdrepos 'cd "$GHREPOS"'
alias cdwork 'cd "$WORK"'
alias in 'cd "$NOTES/00-inbox"'
alias c clear
alias e exit
alias t tmux
alias v 'env NVIM_APPNAME=nvim2 nvim'
alias tp 'terraform plan'
alias k kubectl
alias kc kubectx
alias kn kubens
alias ga 'git add .'
alias gf 'git fetch'
alias gp 'git pull'
alias gs 'git status --short'
alias gd 'git diff'
alias gdc 'git diff --cached'
alias gc 'git commit -m'
alias gti git

function gca
    if set -q argv[1]
        command git commit --amend -m $argv
    else
        command git commit --amend --no-edit
    end
end

function gsh
    if set -q argv[1]; and string match -qr '^[0-9]+$' -- "$argv[1]"
        set argv[1] "HEAD~$argv[1]"
    end
    command git show $argv
end

function gl
    set -l limit
    if set -q argv[1]; and string match -qr '^[0-9]+$' -- "$argv[1]"
        set limit -n "$argv[1]"
        set -e argv[1]
    end
    command git log --color=auto --decorate=short --date=format:'%d.%m.%Y' \
        --format='%C(auto)%h%d%C(reset) %s | %an %ad' $limit $argv
end

function kp
    set -l toggles (command oh-my-posh get toggles); or return
    command oh-my-posh toggle kubectl; or return
    if string match -q '*- kubectl*' -- $toggles
        printf 'Kubernetes prompt enabled\n'
    else
        printf 'Kubernetes prompt disabled\n'
    end
end

function kgp
    if set -q argv[1]
        set -l pods (command kubectl get pods --sort-by=.metadata.creationTimestamp); or return
        printf '%s\n' $pods | command grep -- "$argv[1]"
    else
        command kubectl get pods --sort-by=.metadata.creationTimestamp
    end
end

function kge
    if set -q argv[1]
        command kubectl get events --sort-by=.metadata.creationTimestamp -w -n "$argv[1]"
    else
        command kubectl get events --sort-by=.metadata.creationTimestamp -w
    end
end

function kl
    if test (count $argv) -ne 1
        printf 'Usage: kl POD\n' >&2
        return 2
    end
    set -l viewer less
    if command -q bat
        set viewer bat --style=numbers --color=always
    else if command -q batcat
        set viewer batcat --style=numbers --color=always
    end
    command kubectl logs "$argv[1]" | command $viewer
    for result in $pipestatus
        if test $result -ne 0
            return $result
        end
    end
end

function kpl
    set -l pattern '^'(string escape --style=regex -- "$argv[1]" | string collect --allow-empty)
    set -l pods (command kubectl get pods --no-headers -o custom-columns=':metadata.name')
    or return
    for pod in $pods
        string match -qr -- "$pattern" "$pod"; or continue
        set -l temporary (mktemp ".$pod.log.XXXXXX"); or return
        command kubectl logs "$pod" >"$temporary"; and mv -- "$temporary" "$pod.log"
        or begin
            set -l result $status
            rm -f -- "$temporary"
            return $result
        end
    end
end

function kcl
    set -l pods (command kubectl get pods --sort-by=.metadata.creationTimestamp --no-headers)
    or return
    set -l candidates (string match 'configurator-*' -- $pods)
    if not set -q candidates[1]
        printf 'No configurator pod found\n' >&2
        return 1
    end
    set -l pod (string split --fields 1 --max 1 ' ' -- "$candidates[-1]")
    command kubectl logs "$pod" | command less
    set -l results $pipestatus
    test $results[1] -eq 0; or return $results[1]
    return $results[2]
end

if command -q fd
    set -gx FZF_DEFAULT_COMMAND 'fd --type f --strip-cwd-prefix --hidden --follow --exclude .git'
else if command -q fdfind
    set -gx FZF_DEFAULT_COMMAND 'fdfind --type f --strip-cwd-prefix --hidden --follow --exclude .git'
else
    set -gx FZF_DEFAULT_COMMAND 'find . -type f -not -path "*/.git/*" -print'
end
set -gx FZF_CTRL_T_COMMAND "$FZF_DEFAULT_COMMAND"
if command -q bat
    set -g __dotfiles_preview 'bat --style=numbers --color=always --line-range=:500 -- {}'
else if command -q batcat
    set -g __dotfiles_preview 'batcat --style=numbers --color=always --line-range=:500 -- {}'
else
    set -g __dotfiles_preview "sed -n '1,500p' -- {}"
end
set -gx FZF_CTRL_T_OPTS "--with-shell='fish -c' --preview=\"$__dotfiles_preview\""

function ff
    command fzf --multi --with-shell='fish -c' --preview "$__dotfiles_preview"
end

function ffv
    set -l files (ff); or return
    if set -q files[1]
        v -- $files
    end
end

function __dotfiles_fish_init
    set -l initialization (command $argv 2>/dev/null | string collect)
    or begin
        printf 'dotfiles: %s initialization failed\n' "$argv[1]" >&2
        return 1
    end
    printf '%s\n' "$initialization" | source
    or begin
        printf 'dotfiles: %s returned invalid Fish initialization\n' "$argv[1]" >&2
        return 1
    end
end

if command -q fzf
    __dotfiles_fish_init fzf --fish
end
if command -q zoxide
    __dotfiles_fish_init zoxide init fish
end
function zz
    z -
end
if command -q kubectl
    __dotfiles_fish_init kubectl completion fish
    complete --command k --wraps kubectl
end
if command -q oh-my-posh
    if test -r "$HOME/.oh-my-posh.omp.json"
        set -l provider (path resolve (command -s oh-my-posh))
        if not set -q __dotfiles_fish_omp_provider; or test "$provider" != "$__dotfiles_fish_omp_provider"
            if __dotfiles_fish_init oh-my-posh init fish --config "$HOME/.oh-my-posh.omp.json"
                command oh-my-posh toggle kubectl
                set -g __dotfiles_fish_omp_provider "$provider"
            end
        end
    else
        printf 'dotfiles: Oh My Posh is installed but ~/.oh-my-posh.omp.json is missing\n' >&2
    end
end

bind ctrl-l 'command clear; commandline -f repaint'

if test -r "$HOME/.extras.fish"
    source "$HOME/.extras.fish"
end

function __dotfiles_fish_history --on-event fish_prompt
    set -q fish_private_mode; and return
    set -l history_name fish
    if set -q fish_history
        set history_name "$fish_history"
    end
    test -n "$history_name"; or return

    if not set -q __dotfiles_history_prompts; or test "$__dotfiles_history_prompts" -ge 128
        set -g __dotfiles_history_prompts 0
        # Older Fish versions do not use the same history lock.
        if not string match -qr '^(4\.0|[0-3]\.[0-9]+)\.' -- "$version"
            fish_history="$history_name" command timeout --kill-after=2s 20s \
                "$DOTFILES/scripts/shell-history.py" archive-fish
            if contains -- $status 124 137
                printf 'dotfiles: Fish history archive check timed out\n' >&2
            end
        end
    end
    set -g __dotfiles_history_prompts (math "$__dotfiles_history_prompts + 1")
    builtin history merge
end

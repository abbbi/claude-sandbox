# claude-sandbox cd hook. Source from ~/.bashrc:
#     source /path/to/sandbox/shell/claude-sandbox.bash
#
# Entering a sandbox root (or a dir below it) from outside starts/attaches
# its VM and opens a shell in it (run `claude` there yourself). When that
# shell exits you are back in your host shell, in that directory. Moving around inside the sandbox does not re-trigger.
#
#   CLAUDE_SANDBOX_DISABLE=1   turn the hook off (or use `builtin cd`)
#   CLAUDE_SANDBOX_PATTERN     dir-name glob marking a sandbox (default: PATTERN
#                              from sandbox.conf, else claude_*)
#   a ".claude-sandbox" file   marks any directory as a sandbox root

__claude_sandbox_home=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
__claude_sandbox_bin=$__claude_sandbox_home/bin/claude-sandbox
__claude_sandbox_pattern=$(PATTERN=; . "$__claude_sandbox_home/sandbox.conf" 2>/dev/null; echo "${PATTERN:-claude_*}")

# same rule as `claude-sandbox root`, in-shell so plain cd stays free
__claude_sandbox_match() {
    local d=$1 pat=${CLAUDE_SANDBOX_PATTERN:-$__claude_sandbox_pattern}
    while [ -n "$d" ] && [ "$d" != / ]; do
        # shellcheck disable=SC2053
        if [ -e "$d/.claude-sandbox" ] || [[ ${d##*/} == $pat ]]; then
            printf '%s\n' "$d"; return 0
        fi
        d=${d%/*}
    done
    return 1
}

# physical path first, then the logical one (a symlink named claude_* counts
# too); prints the physical root
__claude_sandbox_root() {
    local r
    __claude_sandbox_match "$(pwd -P)" && return 0
    r=$(__claude_sandbox_match "$PWD") || return 1
    (builtin cd "$r" && pwd -P)
}

cd() {
    builtin cd "$@" || return
    [ -z "${CLAUDE_SANDBOX_DISABLE:-}" ] || return 0
    [ -z "${CLAUDECODE:-}" ] || return 0          # never from inside a claude session
    local root
    root=$(__claude_sandbox_root) || return 0
    # only when entering from outside this sandbox
    case "$(builtin cd "$OLDPWD" 2>/dev/null && pwd -P)/" in "$root"/*) return 0 ;; esac
    "$__claude_sandbox_bin" shell "$PWD"
    return 0
}

alias sbx="$__claude_sandbox_bin"

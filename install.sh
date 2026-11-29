#!/bin/sh
# ============================================================================
# install.sh - curl-style installer/linker for the completer function files.
#
# Usage (remote):  export COMPLETER_RAW_BASE=https://raw.githubusercontent.com/HKDevLoops/completer/main
#                  curl -fsSL "$COMPLETER_RAW_BASE/install.sh" | sh            (menu)
#                  curl -fsSL "$COMPLETER_RAW_BASE/install.sh" | sh -s -- bash  (direct)
# Usage (local):   sh ./install.sh                 (interactive menu)
#                  sh ./install.sh zsh fish        (one or more shells)
#                  sh ./install.sh 2               (menu number also works)
#                  COMPLETER_SHA256=<hex> sh ./install.sh bash   (verify fetch)
#                  COMPLETER_YES=1 sh ./install.sh bash           (skip prompt)
#
# With no arguments and a terminal, an interactive menu lists every supported
# shell together with the config file it will be linked from; you pick the
# shell(s) your completer function should work in. With arguments (shell
# names or menu numbers), those shells are installed directly - useful for
# scripting. With no terminal at all (curl | sh), the shell is auto-detected
# from $SHELL.
#
# For each shell the installer detects the OS + main config, asks permission,
# backs up the old completer file, writes the new one into a sibling
# `completer/` folder beside the config, and adds ONE guarded source block.
# PowerShell uses install.ps1 instead; cmd.exe/clink auto-loads completer.cmd.l
# from its scripts folder. POSIX-sh compatible.
#
# Native APIs only: curl/wget, cp, grep, sed, date, mkdir, mktemp, mv, chmod,
# tr, sha256sum/shasum/openssl, printf, read, uname.
#
# Trust model: this script runs as the invoking user and installs a file that
# the user's shell will later `source`, so downloaded bytes are executable
# code. Hardening:
#   - RAW_BASE must be an https:// URL (cleartext fetches are refused), and
#     curl is additionally pinned with -f --proto '=https' --tlsv1.2.
#   - Set COMPLETER_SHA256 to the expected sha256 (any case) of
#     completer.<ext>; staged bytes are verified before install and discarded
#     on mismatch. With no checksum you trust the host and its TLS chain.
#   - When piped (curl | sh) the installer NEVER picks up completer.<ext>
#     from the current directory; it always fetches. Local files are used
#     only when install.sh itself sits next to them (or COMPLETER_LOCAL=1).
#   - Fetching goes through a private mktemp path under umask 077; installed
#     files and directories are chmod 600/700 so alias data is not
#     world-readable.
#   - Symlinked destination paths (completer dir, function file, alias file,
#     main config) are refused, so a pre-planted link cannot redirect writes.
#   - Paths are single-quote-escaped before being written into the guarded
#     source block, so a quote in $HOME cannot break out of the literal.
# ============================================================================

set -e
umask 077

RAW_BASE=${COMPLETER_RAW_BASE:-https://raw.githubusercontent.com/HKDevLoops/completer/main}

# ---------------------------------------------------------------------------
ic_say() { printf '%s\n' "$*"; }

# Refuse cleartext bases up front (wget has no --proto equivalent).
case "$RAW_BASE" in
    https://*) ;;
    *) printf 'error: COMPLETER_RAW_BASE must start with https:// (got %s)\n' "$RAW_BASE" >&2; exit 1 ;;
esac

ic_normalize() {
    case "$1" in
        nushell) printf 'nu' ;;
        elv)     printf 'elvish' ;;
        osh)     printf 'oil' ;;
        powershell) printf 'pwsh' ;;
        clink)   printf 'cmd' ;;
        dash|ash) printf 'sh' ;;
        *)       printf '%s' "$1" ;;
    esac
}

ic_detect_shell() {
    _ic_sh=$(ic_normalize "${SHELL##*/}")
    case "$_ic_sh" in
        bash|zsh|fish|sh|ksh|tcsh|csh|ion|elvish|nu|xonsh|yash|oil|pwsh|cmd) printf '%s' "$_ic_sh" ;;
        *) printf 'sh' ;;
    esac
}

ic_ext() {
    case "$1" in
        nu|nushell) printf 'nu' ;;
        xonsh)      printf 'xsh' ;;
        pwsh|powershell) printf 'ps1' ;;
        cmd|clink)  printf 'cmd.l' ;;
        *)          printf '%s' "$1" ;;
    esac
}

ic_main_config() {
    _ic_cfg=${XDG_CONFIG_HOME:-$HOME/.config}
    case "$1" in
        bash)    printf '%s' "$HOME/.bashrc" ;;
        zsh)     printf '%s' "$HOME/.zshrc" ;;
        sh)      printf '%s' "$HOME/.profile" ;;
        fish)    printf '%s' "$_ic_cfg/fish/config.fish" ;;
        ksh)     printf '%s' "$HOME/.kshrc" ;;
        tcsh)    printf '%s' "$HOME/.tcshrc" ;;
        csh)     printf '%s' "$HOME/.cshrc" ;;
        ion)     printf '%s' "$_ic_cfg/ion/initrc" ;;
        elvish)  printf '%s' "$_ic_cfg/elvish/rc.elv" ;;
        nu)      printf '%s' "$_ic_cfg/nushell/config.nu" ;;
        xonsh)   printf '%s' "$_ic_cfg/xonsh/.xonshrc" ;;
        yash)    printf '%s' "$HOME/.yashrc" ;;
        oil)     printf '%s' "$_ic_cfg/oils/oshrc" ;;
        *)       printf '%s' "$HOME/.profile" ;;
    esac
}

# Escape single quotes for safe embedding in a single-quoted shell literal:
# a'b -> a'\''b
ic_escape_sq() { printf '%s' "$1" | sed "s/'/'\\\\''/g"; }

ic_source_line() {
    _ic_p=$(ic_escape_sq "$2")
    case "$1" in
        fish|nu|tcsh|csh|ion|oil) printf "source '%s'" "$_ic_p" ;;
        elvish) printf "eval (slurp < '%s')" "$_ic_p" ;;
        xonsh)  printf "execx(open('%s').read(), 'exec', __xonsh__.ctx)" "$_ic_p" ;;
        *)      printf ". '%s'" "$_ic_p" ;;
    esac
}

ic_env_line() {
    _ic_d=$(ic_escape_sq "$2")
    case "$1" in
        fish)     printf "set -gx COMPLETER_ROOT '%s'" "$_ic_d" ;;
        tcsh|csh) printf "setenv COMPLETER_ROOT '%s'" "$_ic_d" ;;
        nu)       printf '$env.COMPLETER_ROOT = %s' "'$_ic_d'" ;;
        elvish)   printf 'set env:COMPLETER_ROOT = %s' "'$_ic_d'" ;;
        ion)      printf '$env::COMPLETER_ROOT = %s' "'$_ic_d'" ;;
        xonsh)    printf '$COMPLETER_ROOT = %s' "'$_ic_d'" ;;
        *)        printf "export COMPLETER_ROOT='%s'" "$_ic_d" ;;
    esac
}

ic_backup() {
    [ -f "$1" ] || [ -L "$1" ] || return 0
    _ic_stamp=$(date +%Y%m%d-%H%M%S)
    cp "$1" "$1.bak.$_ic_stamp"
    printf '  backup -> %s.bak.%s\n' "$1" "$_ic_stamp"
}

# Refuse to write through a symlink planted at a destination path.
ic_check_not_link() {
    if [ -L "$1" ]; then
        printf 'error: %s is a symlink; refusing to write through it. Remove it and re-run.\n' "$1" >&2
        return 1
    fi
    return 0
}

ic_fetch() {
    if command -v curl >/dev/null 2>&1; then
        curl -f -s -S -L --proto '=https' --tlsv1.2 "$1" -o "$2"
    elif command -v wget >/dev/null 2>&1; then
        wget -q "$1" -O "$2"
    else
        printf 'error: need curl or wget to fetch %s\n' "$1" >&2
        return 1
    fi
}

# Private staging directory. mktemp is atomic; the fallback uses mkdir (also
# atomic) so an attacker cannot pre-place a symlink at a predictable path.
ic_tmp_dir() {
    _ic_td=
    if command -v mktemp >/dev/null 2>&1; then
        _ic_td=$(mktemp -d "${TMPDIR:-/tmp}/completer.XXXXXX" 2>/dev/null) || _ic_td=
        if [ -n "$_ic_td" ]; then
            printf '%s' "$_ic_td"
            return 0
        fi
    fi
    _ic_td="${TMPDIR:-/tmp}/completer.$$"
    (umask 077; mkdir "$_ic_td") 2>/dev/null || return 1
    printf '%s' "$_ic_td"
}

# Native sha256 helpers; prints lowercase hex or fails if no tool exists.
ic_hash() {
    _ic_line=
    if command -v sha256sum >/dev/null 2>&1; then
        _ic_line=$(sha256sum "$1" 2>/dev/null) || return 1
        _ic_h=${_ic_line%% *}
    elif command -v shasum >/dev/null 2>&1; then
        _ic_line=$(shasum -a 256 "$1" 2>/dev/null) || return 1
        _ic_h=${_ic_line%% *}
    elif command -v openssl >/dev/null 2>&1; then
        _ic_line=$(openssl dgst -sha256 "$1" 2>/dev/null) || return 1
        _ic_h=${_ic_line##* }
    else
        return 1
    fi
    printf '%s' "$_ic_h" | tr 'A-Z' 'a-z'
}

# Optional integrity gate: $1=file, $2=expected sha256 (empty means skip).
ic_verify() {
    _ic_file=$1; _ic_want=$2
    [ -n "$_ic_want" ] || return 0
    if ! command -v sha256sum >/dev/null 2>&1 &&
       ! command -v shasum >/dev/null 2>&1 &&
       ! command -v openssl >/dev/null 2>&1; then
        printf 'error: COMPLETER_SHA256 set but no sha256 tool available\n' >&2
        return 1
    fi
    _ic_got=$(ic_hash "$_ic_file") || return 1
    _ic_want=$(printf '%s' "$_ic_want" | tr 'A-Z' 'a-z')
    if [ "$_ic_got" != "$_ic_want" ]; then
        printf 'error: sha256 mismatch for %s\n  got      %s\n  expected %s\n' \
            "$_ic_file" "$_ic_got" "$_ic_want" >&2
        return 1
    fi
    ic_say '  sha256 verified'
}

ic_script_dir() {
    _ic_dir=$(CDPATH= cd "$(dirname "$0")" 2>/dev/null && pwd -P) || _ic_dir=$(pwd -P)
    printf '%s' "$_ic_dir"
}

# ---------------------------------------------------------------------------
# Interactive menu: list every shell completer supports, with the config file
# it links from, and let the user pick. Reads from the terminal so
# `curl ... | sh` still works.
# True only if /dev/tty can actually be opened (a bare -r test can pass on a
# device that then fails to open, e.g. under some CI/pty-less environments).
ic_tty() { ( : < /dev/tty ) 2>/dev/null; }

ic_read_tty() {
    if ic_tty; then
        read "$1" < /dev/tty
    else
        read "$1"
    fi
}

ic_menu() {
    # Display goes to stderr so the command substitution captures ONLY the
    # chosen shell name on stdout.
    _menu_say() { ic_say "$@" >&2; }
    _menu_say ''
    _menu_say 'Which shell(s) should the completer function work in?'
    _menu_say '  1) bash     -> ~/.bashrc'
    _menu_say '  2) zsh      -> ~/.zshrc'
    _menu_say '  3) fish     -> ~/.config/fish/config.fish'
    _menu_say '  4) sh       -> ~/.profile          (dash/ash/busybox sh)'
    _menu_say '  5) ksh      -> ~/.kshrc'
    _menu_say '  6) tcsh     -> ~/.tcshrc'
    _menu_say '  7) csh      -> ~/.cshrc'
    _menu_say '  8) ion      -> ~/.config/ion/initrc'
    _menu_say '  9) elvish   -> ~/.config/elvish/rc.elv'
    _menu_say ' 10) nu       -> ~/.config/nushell/config.nu'
    _menu_say ' 11) xonsh    -> ~/.config/xonsh/.xonshrc'
    _menu_say ' 12) yash     -> ~/.yashrc'
    _menu_say ' 13) oil      -> ~/.config/oils/oshrc   (osh/ysh)'
    _menu_say ' 14) pwsh     -> PowerShell profile     (use install.ps1)'
    _menu_say ' 15) cmd      -> clink Lua scripts dir (auto-loaded, no config edit)'
    _menu_say '  q) quit'
    _menu_say ''
    while :; do
        printf 'Choice [1-15, name, or q]: ' >&2
        ic_read_tty _ic_choice || _ic_choice=q
        case "$(printf '%s' "$_ic_choice" | tr 'A-Z' 'a-z')" in
            q|quit|exit|0) return 1 ;;
            1|bash)    printf 'bash'; return 0 ;;
            2|zsh)     printf 'zsh'; return 0 ;;
            3|fish)    printf 'fish'; return 0 ;;
            4|sh|dash|ash) printf 'sh'; return 0 ;;
            5|ksh)     printf 'ksh'; return 0 ;;
            6|tcsh)    printf 'tcsh'; return 0 ;;
            7|csh)     printf 'csh'; return 0 ;;
            8|ion)     printf 'ion'; return 0 ;;
            9|elvish|elv) printf 'elvish'; return 0 ;;
            10|nu|nushell) printf 'nu'; return 0 ;;
            11|xonsh)  printf 'xonsh'; return 0 ;;
            12|yash)   printf 'yash'; return 0 ;;
            13|oil|osh) printf 'oil'; return 0 ;;
            14|pwsh|powershell) printf 'pwsh'; return 0 ;;
            15|cmd|clink) printf 'cmd'; return 0 ;;
            *) _menu_say '  invalid choice; try again.' ;;
        esac
    done
}

ic_valid_shell() {
    case "$1" in
        bash|zsh|fish|sh|ksh|tcsh|csh|ion|elvish|nu|xonsh|yash|oil|pwsh|cmd) return 0 ;;
        *) return 1 ;;
    esac
}

# ---------------------------------------------------------------------------
# Resolve the target list: explicit args win; otherwise menu (tty) or detect.
TARGETS=
if [ $# -gt 0 ]; then
    for a in "$@"; do
        _t=$(ic_normalize "$a")
        case "$_t" in
            1) _t=bash ;; 2) _t=zsh ;; 3) _t=fish ;; 4) _t=sh ;; 5) _t=ksh ;;
            6) _t=tcsh ;; 7) _t=csh ;; 8) _t=ion ;; 9) _t=elvish ;; 10) _t=nu ;;
            11) _t=xonsh ;; 12) _t=yash ;; 13) _t=oil ;; 14) _t=pwsh ;; 15) _t=cmd ;;
        esac
        if ic_valid_shell "$_t"; then
            TARGETS="$TARGETS $_t"
        else
            printf 'unsupported shell: %s\n' "$a" >&2
            printf 'valid: bash zsh fish sh ksh tcsh csh ion elvish nu xonsh yash oil pwsh cmd (or menu numbers 1-15)\n' >&2
            exit 1
        fi
    done
elif [ -z "${COMPLETER_YES:-}" ] && { ic_tty || [ -t 0 ]; }; then
    if _sel=$(ic_menu); then
        TARGETS=" $_sel"
    else
        ic_say 'Aborted.'; exit 0
    fi
else
    TARGETS=" $(ic_detect_shell)"
fi

SCRIPT_DIR=$(ic_script_dir)
# Local files are used only when the installer itself is local (or forced);
# a piped `curl | sh` must never pick up a completer.<ext> from the cwd.
LOCAL_MODE=0
if [ -f "$SCRIPT_DIR/install.sh" ] || [ "${COMPLETER_LOCAL:-}" = 1 ]; then
    LOCAL_MODE=1
fi

OS=$(uname -s 2>/dev/null || printf unknown)

# Install one shell: stage + verify + write completer.<ext> + alias seed into
# the sibling completer/ folder, then add ONE guarded block to the main config.
ic_install_shell() {
    SHELL_TARGET=$1
    EXT=$(ic_ext "$SHELL_TARGET")
    MAIN=$(ic_main_config "$SHELL_TARGET")
    COMPLETER_DIR=$(dirname "$MAIN")/completer
    TARGET="$COMPLETER_DIR/completer.$EXT"
    ALIAS_FILE="$COMPLETER_DIR/alias.$EXT"
    MARKER='# >>> completer:install >>>'
    ENDMARK='# <<< completer:install <<<'

    ic_say ''
    ic_say 'completer installer'
    ic_say "  OS            : $OS"
    ic_say "  Shell         : $SHELL_TARGET"
    ic_say "  Main config   : $MAIN"
    ic_say "  Completer dir : $COMPLETER_DIR"
    ic_say "  Function file : $TARGET"

    # PowerShell has its own installer (dot-sourcing needs PowerShell itself).
    if [ "$SHELL_TARGET" = pwsh ]; then
        ic_say '  PowerShell is installed by install.ps1, not install.sh:'
        ic_say '    . .\\install.ps1    (local)   or   iwr "$env:COMPLETER_RAW_BASE/install.ps1" | iex'
        return 0
    fi

    # cmd.exe/clink: no config file to edit - clink auto-loads *.lua from its
    # scripts folder (%LOCALAPPDATA%\\clink on Windows).
    if [ "$SHELL_TARGET" = cmd ]; then
        if [ "$OS" = Windows_NT ] && [ -n "${LOCALAPPDATA:-}" ]; then
            CLINK_DIR="$LOCALAPPDATA/clink"
            mkdir -p "$CLINK_DIR"
            _ic_tmp=$(ic_tmp_dir) || { printf 'error: cannot create private temp dir\n' >&2; exit 1; }
            trap 'rm -rf "$_ic_tmp"' 0 1 2 15
            _ic_stage="$_ic_tmp/completer.cmd.l"
            _ic_src="$SCRIPT_DIR/completer.cmd.l"
            if [ "$LOCAL_MODE" = 1 ] && [ -f "$_ic_src" ]; then
                cp "$_ic_src" "$_ic_stage"
            else
                ic_say "  Fetching $RAW_BASE/completer.cmd.l ..."
                ic_fetch "$RAW_BASE/completer.cmd.l" "$_ic_stage"
            fi
            ic_verify "$_ic_stage" "${COMPLETER_SHA256:-}" || exit 1
            ic_check_not_link "$CLINK_DIR/completer.cmd.l" || exit 1
            if [ -f "$CLINK_DIR/completer.cmd.l" ]; then ic_backup "$CLINK_DIR/completer.cmd.l"; fi
            mv "$_ic_stage" "$CLINK_DIR/completer.cmd.l"
            ic_say "  wrote -> $CLINK_DIR/completer.cmd.l (clink auto-loads it; restart cmd.exe)"
            rm -rf "$_ic_tmp"; trap - 0 1 2 15
        else
            ic_say '  clink auto-loads Lua scripts from its scripts folder:'
            ic_say '    %LOCALAPPDATA%\\clink\\completer.cmd.l   (Windows)'
            ic_say '  Copy completer.cmd.l there, then restart cmd.exe. Nothing was changed.'
        fi
        return 0
    fi

    # Ask permission on the terminal so `curl ... | sh` still works.
    ANSWER=${COMPLETER_YES:-}
    if [ -z "$ANSWER" ]; then
        if ic_tty; then
            printf 'Add the completer function for %s here and link it? [y/N] ' "$SHELL_TARGET" > /dev/tty
            read ANSWER < /dev/tty || ANSWER=N
        else
            printf 'Add the completer function for %s here and link it? [y/N] ' "$SHELL_TARGET"
            read ANSWER || ANSWER=N
        fi
    fi
    case "$ANSWER" in
        y|Y|yes|YES|1) ;;
        *) ic_say 'Aborted.'; return 0 ;;
    esac

    # Refuse symlinked destinations before creating/writing anything.
    ic_check_not_link "$COMPLETER_DIR" || exit 1
    ic_check_not_link "$MAIN" || exit 1

    # Create the private destination directory before installing anything. Only
    # chmod a directory we actually created - never change the permissions of an
    # existing home/config directory (e.g. $HOME for bash/zsh/sh), which would
    # be an unexpected and potentially disruptive side effect.
    CONFIG_DIR=$(dirname "$MAIN")
    if [ ! -d "$CONFIG_DIR" ]; then
        mkdir -p "$CONFIG_DIR"
        chmod 700 "$CONFIG_DIR" 2>/dev/null || true
    fi
    # Sibling folder beside the config, with a private completions store and a
    # seed alias file. COMPLETER_ROOT is set from the guarded block so runtime
    # writes and alias edits land in this same folder.
    if [ ! -d "$COMPLETER_DIR" ]; then
        mkdir -p "$COMPLETER_DIR/completions"
        chmod 700 "$COMPLETER_DIR" 2>/dev/null || true
    else
        mkdir -p "$COMPLETER_DIR/completions"
    fi
    ic_check_not_link "$TARGET" || exit 1
    ic_check_not_link "$ALIAS_FILE" || exit 1
    if [ ! -f "$ALIAS_FILE" ] && [ -f "$SCRIPT_DIR/alias.$EXT" ]; then
        cp "$SCRIPT_DIR/alias.$EXT" "$ALIAS_FILE"
        chmod 600 "$ALIAS_FILE" 2>/dev/null || true
    fi

    # Stage locally, verify, then move into place. Never write fetched code
    # directly to the path that the shell rc sources.
    _ic_tmp=$(ic_tmp_dir) || { printf 'error: cannot create private temp dir\n' >&2; exit 1; }
    trap 'rm -rf "$_ic_tmp"' 0 1 2 15
    STAGE="$_ic_tmp/completer.$EXT"

    SRC="$SCRIPT_DIR/completer.$EXT"
    if [ "$LOCAL_MODE" = 1 ] && [ -f "$SRC" ]; then
        cp "$SRC" "$STAGE"
    else
        ic_say "  Fetching $RAW_BASE/completer.$EXT ..."
        ic_fetch "$RAW_BASE/completer.$EXT" "$STAGE"
    fi
    ic_verify "$STAGE" "${COMPLETER_SHA256:-}" || exit 1

    ic_backup "$TARGET"
    mv "$STAGE" "$TARGET"
    chmod 600 "$TARGET" 2>/dev/null || true
    ic_say "  wrote -> $TARGET"
    rm -rf "$_ic_tmp"; trap - 0 1 2 15

    # Ensure the main config exists before appending; keep a created file private.
    if [ ! -f "$MAIN" ]; then
        : > "$MAIN"
        chmod 600 "$MAIN" 2>/dev/null || true
    fi

    # Add ONE guarded source block: set the root, load the functions, and load
    # the persistent alias store (so `completer alias add` survives a restart).
    if ! grep -qF "$MARKER" "$MAIN" || ! grep -qF "$ENDMARK" "$MAIN"; then
        ic_backup "$MAIN"
        LINE=$(ic_source_line "$SHELL_TARGET" "$TARGET")
        ALINE=$(ic_source_line "$SHELL_TARGET" "$ALIAS_FILE")
        ENVLINE=$(ic_env_line "$SHELL_TARGET" "$COMPLETER_DIR")
        {
            printf '\n%s\n' "$MARKER"
            printf "# Generated by completer installer. Edit with 'completer alias ...'.\n"
            printf '%s\n' "$ENVLINE"
            printf '%s\n' "$LINE"
            printf '%s\n' "$ALINE"
            printf '%s\n' "$ENDMARK"
            printf '\n'
        } >> "$MAIN"
        ic_say '  linked from main config (functions + aliases).'
    else
        ic_say '  already linked (marker present); nothing to do.'
    fi
    ic_say "Done. Restart $SHELL_TARGET and run 'completer $SHELL_TARGET'."
}

for _target in $TARGETS; do
    ic_install_shell "$_target"
done

#!/usr/bin/env bash
# =============================================================================
# lib/common.sh
# -----------------------------------------------------------------------------
# Platform-independent primitives: logging, run summary, state, backups,
# atomic writes, managed configuration blocks, and small predicates.
#
# This file defines functions and initialises global variables but performs no
# side effects at source time (no installs, no traps), so it is safe to source
# from both bootstrap.sh and the bats test suite.
#
# Portability note: kept compatible with bash 3.2 (the /bin/bash that ships
# with macOS). No associative arrays, no mapfile/readarray, no ${x^^}.
# =============================================================================

# Guard against double-sourcing (these files are always sourced, never executed).
if [ -n "${_WSB_COMMON_LOADED:-}" ]; then
	return 0
fi
_WSB_COMMON_LOADED=1

# -----------------------------------------------------------------------------
# Run-summary accumulators (indexed arrays; bash 3.2 safe).
# -----------------------------------------------------------------------------
SUMMARY_INSTALLED=()
SUMMARY_PRESENT=()
SUMMARY_CONFIGURED=()
SUMMARY_SKIPPED=()
SUMMARY_UNSUPPORTED=()
SUMMARY_WARNINGS=()
SUMMARY_FAILURES=()

# Files backed up during this run (space-delimited list; avoids re-backup).
BACKED_UP_LIST=""

# Temp files to clean up (managed by the caller's EXIT trap).
WSB_TEMP_FILES=""

# -----------------------------------------------------------------------------
# common_init: establish state/log directories, colour, timestamps.
# Honours XDG_STATE_HOME and HOME so tests can redirect everything to a tmpdir.
# -----------------------------------------------------------------------------
common_init() {
	WSB_STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/workstation-bootstrap"
	WSB_BACKUP_DIR="$WSB_STATE_DIR/backups"
	WSB_LOG_DIR="$WSB_STATE_DIR/logs"
	WSB_STATE_FILE="$WSB_STATE_DIR/state.env"
	WSB_REBOOT_FLAG="$WSB_STATE_DIR/reboot-required"
	WSB_RUN_TS="$(date +%Y%m%d-%H%M%S)"

	mkdir -p "$WSB_STATE_DIR" "$WSB_LOG_DIR" "$WSB_BACKUP_DIR"

	# One log file per run; timestamped.
	LOG_FILE="${LOG_FILE:-$WSB_LOG_DIR/bootstrap-$WSB_RUN_TS.log}"
	: >"$LOG_FILE" 2>/dev/null || true

	# Colour only on an interactive terminal and when not disabled.
	if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
		C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
		C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
		C_BLUE=$'\033[34m'; C_CYAN=$'\033[36m'
	else
		C_RESET=""; C_BOLD=""; C_DIM=""
		C_RED=""; C_GREEN=""; C_YELLOW=""; C_BLUE=""; C_CYAN=""
	fi
}

# -----------------------------------------------------------------------------
# Logging. Every message is timestamped and appended (plain) to the log file,
# and printed (coloured) to the terminal. Secrets are never passed to these.
# -----------------------------------------------------------------------------
_log_file_line() {
	# $1 = level, $2 = message
	if [ -n "${LOG_FILE:-}" ]; then
		printf '%s [%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$2" \
			>>"$LOG_FILE" 2>/dev/null || true
	fi
}

info()    { _log_file_line "INFO"  "$*"; printf '%s\n' "$*"; }
step()    { _log_file_line "STEP"  "$*"; printf '\n%s==>%s %s%s%s\n' "${C_BLUE}" "${C_RESET}" "${C_BOLD}" "$*" "${C_RESET}"; }
success() { _log_file_line "OK"    "$*"; printf '%s✓%s %s\n' "${C_GREEN}" "${C_RESET}" "$*"; }
warn()    { _log_file_line "WARN"  "$*"; printf '%s! %s%s\n' "${C_YELLOW}" "$*" "${C_RESET}" >&2; }
error()   { _log_file_line "ERROR" "$*"; printf '%s✗ %s%s\n' "${C_RED}" "$*" "${C_RESET}" >&2; }
debug()   { [ -n "${WSB_DEBUG:-}" ] && { _log_file_line "DEBUG" "$*"; printf '%s%s%s\n' "${C_DIM}" "$*" "${C_RESET}" >&2; }; return 0; }

# die: log a fatal error and exit non-zero (for critical dependency failures).
die() {
	error "$*"
	exit 1
}

# -----------------------------------------------------------------------------
# Per-item status reporting. Records into the summary buckets AND prints a
# right-aligned status label. Statuses: installed / present / configured /
# skipped / unsupported / failed / warning.
# -----------------------------------------------------------------------------
_status_print() {
	# $1 = colour, $2 = label, $3 = item name
	printf '  %s%-14s%s %s\n' "$1" "[$2]" "${C_RESET}" "$3"
}

mark_installed()   { SUMMARY_INSTALLED+=("$1");   _log_file_line "INSTALLED" "$1";   _status_print "${C_GREEN}"  "installed"      "$1"; }
mark_present()     { SUMMARY_PRESENT+=("$1");     _log_file_line "PRESENT" "$1";     _status_print "${C_DIM}"    "already present" "$1"; }
mark_configured()  { SUMMARY_CONFIGURED+=("$1");  _log_file_line "CONFIGURED" "$1";  _status_print "${C_CYAN}"   "configured"     "$1"; }
mark_skipped()     { SUMMARY_SKIPPED+=("$1");     _log_file_line "SKIPPED" "$1";     _status_print "${C_DIM}"    "skipped"        "$1"; }
mark_unsupported() { SUMMARY_UNSUPPORTED+=("$1"); _log_file_line "UNSUPPORTED" "$1"; _status_print "${C_YELLOW}" "unsupported"    "$1"; }
mark_failed()      { SUMMARY_FAILURES+=("$1");    _log_file_line "FAILED" "$1";      _status_print "${C_RED}"    "failed"         "$1"; }
mark_warning()     { SUMMARY_WARNINGS+=("$1");    warn "$1"; }

# Count helper (bash 3.2 safe).
_arr_count() { eval "printf '%s' \"\${#$1[@]}\""; }

# -----------------------------------------------------------------------------
# Command / privilege helpers.
# -----------------------------------------------------------------------------
command_exists() { command -v "$1" >/dev/null 2>&1; }

is_root() { [ "$(id -u)" -eq 0 ]; }

require_not_root() {
	if is_root; then
		die "Do not run bootstrap as root or via sudo. Run it as your normal user: ./bootstrap.sh"
	fi
}

# Run a command with root privileges via sudo (never runs the whole script as
# root). Callers gate this behind confirmation for security-sensitive actions.
as_root() {
	if is_root; then
		"$@"
	else
		sudo "$@"
	fi
}

# -----------------------------------------------------------------------------
# Temp-file management + logged command execution.
# -----------------------------------------------------------------------------
make_temp() {
	local t
	t="$(mktemp "${TMPDIR:-/tmp}/wsb.XXXXXX")"
	WSB_TEMP_FILES="$WSB_TEMP_FILES $t"
	printf '%s' "$t"
}

cleanup_temp_files() {
	local f
	for f in $WSB_TEMP_FILES; do
		[ -e "$f" ] && rm -f "$f" 2>/dev/null || true
	done
	WSB_TEMP_FILES=""
}

# run_cmd: log the command line, execute it, tee output into the log. Returns
# the command's own exit status (not tee's), so callers can branch on it.
# (Named run_cmd rather than run to avoid clashing with Bats' `run` in tests.)
run_cmd() {
	_log_file_line "EXEC" "$*"
	if [ -n "${LOG_FILE:-}" ]; then
		"$@" 2>&1 | tee -a "$LOG_FILE"
		return "${PIPESTATUS[0]}"
	fi
	"$@"
}

# -----------------------------------------------------------------------------
# Confirmation for security-sensitive / privileged / destructive actions.
# Non-interactive runs may set BOOTSTRAP_ASSUME_YES=1. With no tty and no
# assume-yes, we decline (safer than hanging or acting unattended).
# -----------------------------------------------------------------------------
confirm() {
	local prompt="$1" default="${2:-n}" reply hint
	if [ "${BOOTSTRAP_ASSUME_YES:-0}" = "1" ]; then
		return 0
	fi
	if [ ! -r /dev/tty ]; then
		warn "No interactive terminal available; skipping action that needs confirmation:"
		warn "  $prompt"
		return 1
	fi
	hint="[y/N]"
	[ "$default" = "y" ] && hint="[Y/n]"
	printf '%s %s ' "$prompt" "$hint" >/dev/tty
	read -r reply </dev/tty || reply=""
	[ -z "$reply" ] && reply="$default"
	case "$reply" in
		[yY] | [yY][eE][sS]) return 0 ;;
		*) return 1 ;;
	esac
}

# -----------------------------------------------------------------------------
# Backups: copy a file into a per-run backup directory before first change.
# Never backs up the same path twice per run; never backs up a missing file.
# -----------------------------------------------------------------------------
backup_file() {
	local src="$1"
	[ -e "$src" ] || [ -L "$src" ] || return 0
	case " $BACKED_UP_LIST " in
		*" $src "*) return 0 ;; # already backed up this run
	esac
	local dest="$WSB_BACKUP_DIR/$WSB_RUN_TS"
	mkdir -p "$dest"
	# Flatten path into a filename-safe form to avoid deep tree creation.
	local flat
	flat="$(printf '%s' "$src" | sed 's|/|_|g; s|^_||')"
	cp -a "$src" "$dest/$flat" 2>/dev/null || cp "$src" "$dest/$flat" 2>/dev/null || true
	BACKED_UP_LIST="$BACKED_UP_LIST $src"
	debug "Backed up $src -> $dest/$flat"
}

# -----------------------------------------------------------------------------
# Atomic file write: content arrives on stdin, replaces dest atomically.
# -----------------------------------------------------------------------------
atomic_write_from_stdin() {
	local dest="$1"
	local dir tmp
	dir="$(dirname "$dest")"
	mkdir -p "$dir"
	tmp="$(mktemp "$dir/.wsb.XXXXXX")"
	cat >"$tmp"
	mv "$tmp" "$dest"
}

# ensure_file_content: write DESIRED content (a file) to DEST only if it differs
# from what's already there. Backs up an existing, differing file first.
# Echoes: unchanged | created | updated
ensure_file_content() {
	local dest="$1" content_file="$2"
	if [ -f "$dest" ] && cmp -s "$content_file" "$dest"; then
		printf 'unchanged'
		return 0
	fi
	local status="created"
	if [ -e "$dest" ] || [ -L "$dest" ]; then
		status="updated"
		backup_file "$dest"
	fi
	atomic_write_from_stdin "$dest" <"$content_file"
	printf '%s' "$status"
}

# -----------------------------------------------------------------------------
# Symlink helpers.
# -----------------------------------------------------------------------------
symlink_points_to_expected_target() {
	local link="$1" target="$2"
	[ -L "$link" ] || return 1
	[ "$(readlink "$link")" = "$target" ]
}

# ensure_symlink: make LINK point at TARGET. If it already does, no-op. If a
# regular file or a differently-pointed symlink exists, back it up, then link.
# Echoes: unchanged | linked | relinked
ensure_symlink() {
	local target="$1" link="$2"
	if symlink_points_to_expected_target "$link" "$target"; then
		printf 'unchanged'
		return 0
	fi
	local status="linked"
	mkdir -p "$(dirname "$link")"
	if [ -e "$link" ] || [ -L "$link" ]; then
		status="relinked"
		backup_file "$link"
		rm -f "$link"
	fi
	ln -s "$target" "$link"
	printf '%s' "$status"
}

# -----------------------------------------------------------------------------
# Managed configuration blocks (e.g. the workstation-bootstrap Zsh block).
# Markers are fixed strings compared with awk exact-line matching.
# -----------------------------------------------------------------------------
WSB_BLOCK_BEGIN="# >>> workstation-bootstrap >>>"
WSB_BLOCK_END="# <<< workstation-bootstrap <<<"

managed_block_present() {
	# $1 = file, $2 = begin marker (defaults to WSB_BLOCK_BEGIN)
	local file="$1" begin="${2:-$WSB_BLOCK_BEGIN}"
	[ -f "$file" ] || return 1
	grep -Fxq "$begin" "$file"
}

extract_managed_block() {
	# Echoes the inner content (between, excluding the markers).
	local file="$1" begin="${2:-$WSB_BLOCK_BEGIN}" end="${3:-$WSB_BLOCK_END}"
	[ -f "$file" ] || return 0
	awk -v b="$begin" -v e="$end" '
		$0==b {inblock=1; next}
		$0==e {inblock=0; next}
		inblock {print}
	' "$file"
}

managed_block_matches() {
	# True when the block exists and its inner content equals the desired file.
	local file="$1" content_file="$2" begin="${3:-$WSB_BLOCK_BEGIN}" end="${4:-$WSB_BLOCK_END}"
	managed_block_present "$file" "$begin" || return 1
	local current desired
	current="$(extract_managed_block "$file" "$begin" "$end")"
	desired="$(cat "$content_file")"
	[ "$current" = "$desired" ]
}

# Render the full file text (to stdout) with the block inserted or replaced.
_render_with_block() {
	local file="$1" content_file="$2" begin="$3" end="$4"
	if [ -f "$file" ] && managed_block_present "$file" "$begin"; then
		# Replace existing block, preserving everything outside it.
		awk -v b="$begin" -v e="$end" -v cf="$content_file" '
			$0==b {
				print b
				while ((getline line < cf) > 0) print line
				close(cf)
				print e
				inblock=1
				next
			}
			inblock && $0==e { inblock=0; next }
			inblock { next }
			{ print }
		' "$file"
	else
		# Append. Preserve existing content; separate with one blank line.
		if [ -f "$file" ]; then
			cat "$file"
			if [ -s "$file" ] && [ -n "$(tail -c 1 "$file")" ]; then
				printf '\n'
			fi
			[ -s "$file" ] && printf '\n'
		fi
		printf '%s\n' "$begin"
		cat "$content_file"
		printf '%s\n' "$end"
	fi
}

# upsert_managed_block: insert/replace/no-op the block idempotently, atomically,
# backing up before the first modification. Echoes: unchanged | inserted | replaced
upsert_managed_block() {
	local file="$1" content_file="$2" begin="${3:-$WSB_BLOCK_BEGIN}" end="${4:-$WSB_BLOCK_END}"
	if managed_block_matches "$file" "$content_file" "$begin" "$end"; then
		printf 'unchanged'
		return 0
	fi
	local status="inserted"
	if managed_block_present "$file" "$begin"; then
		status="replaced"
	fi
	[ -e "$file" ] && backup_file "$file"
	local rendered
	rendered="$(make_temp)"
	_render_with_block "$file" "$content_file" "$begin" "$end" >"$rendered"
	atomic_write_from_stdin "$file" <"$rendered"
	printf '%s' "$status"
}

# -----------------------------------------------------------------------------
# State file (key=value). Machine state is always re-verified; the state file
# is used only for continuation, progress, and logging — never as the sole
# source of truth.
# -----------------------------------------------------------------------------
state_set() {
	# $1 = key, $2 = value. Atomic rewrite preserving other keys.
	local key="$1" value="$2" tmp
	mkdir -p "$(dirname "$WSB_STATE_FILE")"
	tmp="$(mktemp "$(dirname "$WSB_STATE_FILE")/.state.XXXXXX")"
	if [ -f "$WSB_STATE_FILE" ]; then
		grep -v "^${key}=" "$WSB_STATE_FILE" >"$tmp" 2>/dev/null || true
	fi
	printf '%s=%s\n' "$key" "$value" >>"$tmp"
	mv "$tmp" "$WSB_STATE_FILE"
}

state_get() {
	# $1 = key. Echoes value or empty.
	local key="$1"
	[ -f "$WSB_STATE_FILE" ] || return 0
	local line
	line="$(grep "^${key}=" "$WSB_STATE_FILE" 2>/dev/null | tail -n 1)"
	printf '%s' "${line#*=}"
}

# -----------------------------------------------------------------------------
# Reboot tracking. reboot_required is true if EITHER our flag exists OR the
# OS signals a pending reboot (Ubuntu writes /run/reboot-required after some
# apt operations, e.g. kernel/driver changes).
# -----------------------------------------------------------------------------
mark_reboot_required() {
	local reason="${1:-unspecified}"
	mkdir -p "$(dirname "$WSB_REBOOT_FLAG")"
	printf '%s\n' "$reason" >"$WSB_REBOOT_FLAG"
	state_set "reboot_pending" "1"
	state_set "reboot_reason" "$reason"
}

clear_reboot_required() {
	rm -f "$WSB_REBOOT_FLAG" 2>/dev/null || true
	state_set "reboot_pending" "0"
	state_set "reboot_reason" ""
}

reboot_required() {
	[ -f "$WSB_REBOOT_FLAG" ] && return 0
	[ -f /run/reboot-required ] && return 0
	[ -f /var/run/reboot-required ] && return 0
	return 1
}

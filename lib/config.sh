#!/usr/bin/env bash
# =============================================================================
# lib/config.sh
# -----------------------------------------------------------------------------
# Idempotent configuration of shell, prompt, tmux, git, and the default login
# shell. Every function inspects current state and changes only what it owns.
#
# Requires REPO_DIR to be set (the absolute path of the repository root).
# =============================================================================

if [ -n "${_WSB_CONFIG_LOADED:-}" ]; then
	return 0
fi
_WSB_CONFIG_LOADED=1

# -----------------------------------------------------------------------------
# Managed Zsh block: insert/replace/no-op the workstation-bootstrap block in
# ~/.zshrc without touching anything else in the file.
# -----------------------------------------------------------------------------
configure_zsh_block() {
	local zshrc="$HOME/.zshrc"
	local block_src="$REPO_DIR/dotfiles/zshrc.block"
	if [ ! -f "$block_src" ]; then
		mark_warning "Zsh block source missing: $block_src"
		return 1
	fi
	local result
	result="$(upsert_managed_block "$zshrc" "$block_src")"
	case "$result" in
		unchanged) mark_present  ".zshrc managed block" ;;
		inserted)  mark_configured ".zshrc managed block (inserted)" ;;
		replaced)  mark_configured ".zshrc managed block (updated)" ;;
	esac
}

# -----------------------------------------------------------------------------
# Starship: symlink ~/.config/starship.toml to the repo file (backup first).
# -----------------------------------------------------------------------------
configure_starship() {
	local target="$REPO_DIR/config/starship.toml"
	local link="${XDG_CONFIG_HOME:-$HOME/.config}/starship.toml"
	[ -f "$target" ] || { mark_warning "starship.toml missing in repo"; return 1; }
	local result
	result="$(ensure_symlink "$target" "$link")"
	case "$result" in
		unchanged) mark_present  "starship config" ;;
		linked)    mark_configured "starship config (linked)" ;;
		relinked)  mark_configured "starship config (relinked; old file backed up)" ;;
	esac
}

# -----------------------------------------------------------------------------
# tmux: symlink ~/.tmux.conf to the repo file (backup first).
# -----------------------------------------------------------------------------
configure_tmux() {
	local target="$REPO_DIR/dotfiles/tmux.conf"
	local link="$HOME/.tmux.conf"
	[ -f "$target" ] || { mark_warning "tmux.conf missing in repo"; return 1; }
	local result
	result="$(ensure_symlink "$target" "$link")"
	case "$result" in
		unchanged) mark_present  "tmux config" ;;
		linked)    mark_configured "tmux config (linked)" ;;
		relinked)  mark_configured "tmux config (relinked; old file backed up)" ;;
	esac
}

# -----------------------------------------------------------------------------
# Git: add an [include] of config/gitconfig to ~/.gitconfig exactly once.
# Never overwrites identity/auth; only manages our own include entry.
# -----------------------------------------------------------------------------
configure_git_include() {
	command_exists git || { mark_skipped "git config (git unavailable)"; return 1; }
	local inc="$REPO_DIR/config/gitconfig"
	[ -f "$inc" ] || { mark_warning "config/gitconfig missing in repo"; return 1; }
	local existing
	existing="$(git config --global --get-all include.path 2>/dev/null || true)"
	if printf '%s\n' "$existing" | grep -Fxq "$inc"; then
		mark_present "git include (project defaults)"
		return 0
	fi
	# Back up ~/.gitconfig before the first modification.
	[ -f "$HOME/.gitconfig" ] && backup_file "$HOME/.gitconfig"
	if git config --global --add include.path "$inc"; then
		mark_configured "git include (project defaults)"
		return 0
	fi
	mark_failed "git include"
	return 1
}

# -----------------------------------------------------------------------------
# Default login shell -> Zsh (only when needed).
# -----------------------------------------------------------------------------

# current_login_shell: the registered login shell for this user (cross-platform).
current_login_shell() {
	local user shell
	user="$(id -un)"
	if [ "${IS_MACOS:-0}" = "1" ]; then
		shell="$(dscl . -read "/Users/$user" UserShell 2>/dev/null | awk '{print $2}')"
	else
		shell="$(getent passwd "$user" 2>/dev/null | cut -d: -f7)"
	fi
	[ -n "$shell" ] || shell="${SHELL:-}"
	printf '%s' "$shell"
}

# zsh_registered_in_etc_shells PATH_TO_ZSH : true if listed in /etc/shells.
zsh_registered_in_etc_shells() {
	local zsh_path="$1"
	[ -r /etc/shells ] || return 1
	grep -Fxq "$zsh_path" /etc/shells
}

# preferred_zsh_path: the zsh executable we want as the login shell.
# On macOS this is normally the system /bin/zsh; on Ubuntu the APT /usr/bin/zsh.
preferred_zsh_path() {
	if command_exists zsh; then
		command -v zsh
		return 0
	fi
	for p in /bin/zsh /usr/bin/zsh; do
		[ -x "$p" ] && { printf '%s' "$p"; return 0; }
	done
	return 1
}

# configure_default_shell: change the login shell to Zsh if it is not already,
# after verifying the target is registered in /etc/shells. Never re-runs chsh
# when the shell is already Zsh.
configure_default_shell() {
	if [ "${ENABLE_SET_DEFAULT_SHELL:-true}" != "true" ]; then
		mark_skipped "default shell change (disabled in packages.conf)"
		return 0
	fi
	local zsh_path current
	zsh_path="$(preferred_zsh_path || true)"
	if [ -z "$zsh_path" ]; then
		mark_skipped "default shell (zsh not installed)"
		return 0
	fi
	current="$(current_login_shell)"
	case "$current" in
		*/zsh)
			mark_present "default shell (already zsh)"
			return 0
			;;
	esac
	# Ensure the target zsh is a registered login shell where applicable.
	if [ -r /etc/shells ] && ! zsh_registered_in_etc_shells "$zsh_path"; then
		info "Registering $zsh_path in /etc/shells"
		if ! printf '%s\n' "$zsh_path" | as_root tee -a /etc/shells >/dev/null 2>&1; then
			mark_warning "Could not add $zsh_path to /etc/shells; skipping shell change"
			return 1
		fi
	fi
	info "Changing login shell to $zsh_path (may prompt for your password)"
	if chsh -s "$zsh_path" >/dev/null 2>&1; then
		mark_configured "default shell -> zsh (effective after next login)"
		state_set "login_shell_changed" "1"
		return 0
	fi
	mark_warning "chsh did not complete; change your shell manually: chsh -s $zsh_path"
	return 1
}

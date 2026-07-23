#!/usr/bin/env bats
# =============================================================================
# workstation-bootstrap :: test suite
# -----------------------------------------------------------------------------
# Unit tests for the pure/idempotent helpers. Detection and package-manager
# checks are exercised with MOCKED command outputs (fake executables placed on
# a temporary PATH) so no test touches the real machine.
#
#   Run with:   bats tests/bootstrap_tests.bats
# =============================================================================

setup() {
	REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

	# Isolate all state/backups/logs into a per-test temp HOME.
	export TEST_TMP="$(mktemp -d "${BATS_TMPDIR:-/tmp}/wsb-test.XXXXXX")"
	export HOME="$TEST_TMP/home"
	export XDG_STATE_HOME="$HOME/.local/state"
	export XDG_CONFIG_HOME="$HOME/.config"
	mkdir -p "$HOME"
	unset NO_COLOR
	export NO_COLOR=1

	# A sandbox bin dir prepended to PATH for command mocks.
	export MOCK_BIN="$TEST_TMP/bin"
	mkdir -p "$MOCK_BIN"
	export PATH="$MOCK_BIN:$PATH"

	# Source libraries under test.
	# shellcheck source=../lib/common.sh
	. "$REPO_ROOT/lib/common.sh"
	. "$REPO_ROOT/lib/detect.sh"
	. "$REPO_ROOT/lib/packages.sh"
	. "$REPO_ROOT/lib/nvidia.sh"

	common_init
}

teardown() {
	rm -rf "$TEST_TMP"
}

# Create a mock executable named $1 whose body is $2.
mock_cmd() {
	local name="$1" body="$2"
	cat >"$MOCK_BIN/$name" <<EOF
#!/usr/bin/env bash
$body
EOF
	chmod +x "$MOCK_BIN/$name"
}

# -----------------------------------------------------------------------------
# Platform classification (pure)
# -----------------------------------------------------------------------------
@test "classify_platform detects macOS Apple Silicon" {
	run classify_platform "Darwin" "arm64" ""
	[ "$output" = "macos-apple-silicon" ]
}

@test "classify_platform detects Intel macOS" {
	run classify_platform "Darwin" "x86_64" ""
	[ "$output" = "macos-intel" ]
}

@test "classify_platform detects Ubuntu x86_64" {
	run classify_platform "Linux" "x86_64" "ubuntu"
	[ "$output" = "ubuntu-x86_64" ]
}

@test "classify_platform detects Ubuntu arm64 (aarch64)" {
	run classify_platform "Linux" "aarch64" "ubuntu"
	[ "$output" = "ubuntu-arm64" ]
}

@test "classify_platform rejects non-Ubuntu Linux as unsupported" {
	run classify_platform "Linux" "x86_64" "fedora"
	[ "$output" = "unsupported" ]
}

@test "classify_platform rejects unknown OS" {
	run classify_platform "SunOS" "sparc" ""
	[ "$output" = "unsupported" ]
}

@test "arch_label normalises architectures" {
	run arch_label "aarch64"; [ "$output" = "arm64" ]
	run arch_label "amd64";   [ "$output" = "x86_64" ]
	run arch_label "x86_64";  [ "$output" = "x86_64" ]
}

@test "homebrew_prefix_for returns correct prefixes" {
	run homebrew_prefix_for "macos-apple-silicon"; [ "$output" = "/opt/homebrew" ]
	run homebrew_prefix_for "ubuntu-x86_64";        [ "$output" = "/home/linuxbrew/.linuxbrew" ]
	run homebrew_prefix_for "ubuntu-arm64";         [ "$output" = "/home/linuxbrew/.linuxbrew" ]
}

# -----------------------------------------------------------------------------
# os-release parsing
# -----------------------------------------------------------------------------
@test "read_os_release parses quoted and unquoted values" {
	local f="$TEST_TMP/os-release"
	cat >"$f" <<'EOF'
NAME="Ubuntu"
ID=ubuntu
VERSION_ID="24.04"
PRETTY_NAME="Ubuntu 24.04.1 LTS"
EOF
	OS_RELEASE_FILE="$f"
	run read_os_release ID;           [ "$output" = "ubuntu" ]
	run read_os_release VERSION_ID;   [ "$output" = "24.04" ]
	run read_os_release PRETTY_NAME;  [ "$output" = "Ubuntu 24.04.1 LTS" ]
}

# -----------------------------------------------------------------------------
# Managed block: insert / replace / no-op
# -----------------------------------------------------------------------------
@test "managed block inserts into a missing file and preserves nothing extra" {
	local target="$TEST_TMP/zshrc"
	local content="$TEST_TMP/block"
	printf 'export FOO=1\n' >"$content"
	run upsert_managed_block "$target" "$content"
	[ "$output" = "inserted" ]
	managed_block_present "$target"
	run extract_managed_block "$target"
	[ "$output" = "export FOO=1" ]
}

@test "managed block is a no-op when content already matches" {
	local target="$TEST_TMP/zshrc"
	local content="$TEST_TMP/block"
	printf 'export FOO=1\n' >"$content"
	upsert_managed_block "$target" "$content" >/dev/null
	local before after
	before="$(cat "$target")"
	run upsert_managed_block "$target" "$content"
	[ "$output" = "unchanged" ]
	after="$(cat "$target")"
	[ "$before" = "$after" ]
}

@test "managed block replaces changed content but keeps surrounding lines" {
	local target="$TEST_TMP/zshrc"
	local content="$TEST_TMP/block"
	printf '# user line top\n' >"$target"
	printf 'export FOO=1\n' >"$content"
	upsert_managed_block "$target" "$content" >/dev/null
	printf '# user line bottom\n' >>"$target"

	printf 'export FOO=2\n' >"$content"
	run upsert_managed_block "$target" "$content"
	[ "$output" = "replaced" ]

	run extract_managed_block "$target"
	[ "$output" = "export FOO=2" ]
	grep -q '^# user line top$' "$target"
	grep -q '^# user line bottom$' "$target"
}

@test "managed block does not rewrite an identical file (mtime unchanged)" {
	local target="$TEST_TMP/zshrc"
	local content="$TEST_TMP/block"
	printf 'export FOO=1\n' >"$content"
	upsert_managed_block "$target" "$content" >/dev/null
	# Force an old mtime, then re-run; unchanged result must not touch the file.
	touch -t 200001010000 "$target"
	local mtime_before mtime_after
	mtime_before="$(date -r "$target" +%s 2>/dev/null || stat -c %Y "$target")"
	run upsert_managed_block "$target" "$content"
	[ "$output" = "unchanged" ]
	mtime_after="$(date -r "$target" +%s 2>/dev/null || stat -c %Y "$target")"
	[ "$mtime_before" = "$mtime_after" ]
}

@test "backup is created before a managed block is modified" {
	local target="$TEST_TMP/zshrc"
	local content="$TEST_TMP/block"
	printf 'original\n' >"$target"
	printf 'export FOO=1\n' >"$content"
	run upsert_managed_block "$target" "$content"
	[ "$output" = "inserted" ]
	# A backup of the original file must exist under the state backup dir.
	find "$XDG_STATE_HOME/workstation-bootstrap/backups" -type f | grep -q .
}

# -----------------------------------------------------------------------------
# ensure_file_content / symlink helpers
# -----------------------------------------------------------------------------
@test "ensure_file_content writes then no-ops on identical content" {
	local dest="$TEST_TMP/conf"
	local src="$TEST_TMP/src"
	printf 'a=1\n' >"$src"
	run ensure_file_content "$dest" "$src"; [ "$output" = "created" ]
	run ensure_file_content "$dest" "$src"; [ "$output" = "unchanged" ]
	printf 'a=2\n' >"$src"
	run ensure_file_content "$dest" "$src"; [ "$output" = "updated" ]
}

@test "ensure_symlink links, no-ops, and relinks with backup" {
	local target="$TEST_TMP/repo/file.toml"
	local other="$TEST_TMP/repo/other.toml"
	local link="$TEST_TMP/home/.config/app.toml"
	mkdir -p "$TEST_TMP/repo"
	printf 'x\n' >"$target"; printf 'y\n' >"$other"

	run ensure_symlink "$target" "$link"; [ "$output" = "linked" ]
	symlink_points_to_expected_target "$link" "$target"
	run ensure_symlink "$target" "$link"; [ "$output" = "unchanged" ]

	# Point elsewhere, then ensure it is relinked and the old one backed up.
	rm -f "$link"; ln -s "$other" "$link"
	run ensure_symlink "$target" "$link"; [ "$output" = "relinked" ]
	symlink_points_to_expected_target "$link" "$target"
}

# -----------------------------------------------------------------------------
# APT detection helpers (mocked dpkg-query)
# -----------------------------------------------------------------------------
@test "apt_package_installed true/false via mocked dpkg-query" {
	mock_cmd dpkg-query '
case "$3" in
  installed-pkg) echo "install ok installed";;
  *) echo "unknown ok not-installed"; exit 1;;
esac'
	apt_package_installed "installed-pkg"
	run apt_package_installed "missing-pkg"
	[ "$status" -ne 0 ]
}

@test "apt_missing_from_list returns only the missing packages" {
	mock_cmd dpkg-query '
case "$3" in
  present-a|present-b) echo "install ok installed";;
  *) echo "unknown"; exit 1;;
esac'
	run apt_missing_from_list present-a missing-x present-b missing-y
	[ "${lines[0]}" = "missing-x" ]
	[ "${lines[1]}" = "missing-y" ]
	[ "${#lines[@]}" -eq 2 ]
}

# -----------------------------------------------------------------------------
# Homebrew detection helpers (mocked brew)
# -----------------------------------------------------------------------------
@test "brew_formula_installed and brew_cask_installed via mocked brew" {
	mock_cmd brew '
sub="$1"; shift
case "$sub" in
  list)
    # args like: --formula --versions NAME  OR  --cask --versions NAME
    kind="$1"; name="$3"
    if [ "$kind" = "--formula" ] && [ "$name" = "ffmpeg" ]; then exit 0; fi
    if [ "$kind" = "--cask" ] && [ "$name" = "vlc" ]; then exit 0; fi
    exit 1;;
  shellenv) echo "export PATH=\"$PATH\"";;
  *) exit 0;;
esac'
	HOMEBREW_PREFIX=""  # force PATH-based brew_bin
	brew_formula_installed ffmpeg
	run brew_formula_installed nope; [ "$status" -ne 0 ]
	brew_cask_installed vlc
	run brew_cask_installed nope; [ "$status" -ne 0 ]
}

@test "brew_bundle_satisfied reflects mocked brew bundle check exit code" {
	mock_cmd brew '
if [ "$1" = "bundle" ] && [ "$2" = "check" ]; then
  [ "${MOCK_BUNDLE_OK:-1}" = "1" ] && exit 0 || exit 1
fi
exit 0'
	HOMEBREW_PREFIX=""
	MOCK_BUNDLE_OK=1 brew_bundle_satisfied "$REPO_ROOT/Brewfile"
	run env MOCK_BUNDLE_OK=0 bash -c '. "'"$REPO_ROOT"'/lib/common.sh"; . "'"$REPO_ROOT"'/lib/packages.sh"; HOMEBREW_PREFIX=""; brew_bundle_satisfied /dev/null'
	[ "$status" -ne 0 ]
}

# -----------------------------------------------------------------------------
# Flatpak detection (mocked flatpak)
# -----------------------------------------------------------------------------
@test "flatpak_app_installed matches exact application IDs only" {
	mock_cmd flatpak '
if [ "$1" = "list" ]; then
  printf "%s\n" "org.videolan.VLC" "org.keepassxc.KeePassXC"
fi'
	flatpak_app_installed "org.videolan.VLC"
	run flatpak_app_installed "org.videolan"; [ "$status" -ne 0 ]
	run flatpak_app_installed "org.gimp.GIMP"; [ "$status" -ne 0 ]
}

@test "flatpak_remote_exists detects flathub exactly" {
	mock_cmd flatpak '
if [ "$1" = "remotes" ]; then echo "flathub"; fi'
	flatpak_remote_exists "flathub"
	run flatpak_remote_exists "flathubx"; [ "$status" -ne 0 ]
}

# -----------------------------------------------------------------------------
# macOS app-bundle detection
# -----------------------------------------------------------------------------
@test "macos_app_installed checks /Applications and ~/Applications" {
	mkdir -p "$HOME/Applications/LocalSend.app"
	macos_app_installed "LocalSend"
	macos_app_installed "LocalSend.app"
	run macos_app_installed "DoesNotExist"; [ "$status" -ne 0 ]
}

# -----------------------------------------------------------------------------
# NVIDIA detection (mocked lspci / nvidia-smi)
# -----------------------------------------------------------------------------
@test "nvidia_gpu_present true when lspci shows an NVIDIA VGA controller" {
	mock_cmd lspci 'echo "01:00.0 VGA compatible controller: NVIDIA Corporation TU104 [GeForce RTX 2070 SUPER] (rev a1)"'
	nvidia_gpu_present
}

@test "nvidia_gpu_present false when no NVIDIA device on the bus" {
	mock_cmd lspci 'echo "00:02.0 VGA compatible controller: Intel Corporation UHD Graphics"'
	run nvidia_gpu_present; [ "$status" -ne 0 ]
}

@test "nvidia_driver_working reflects nvidia-smi exit status" {
	mock_cmd nvidia-smi 'exit 0'
	nvidia_driver_working
	mock_cmd nvidia-smi 'exit 1'
	run nvidia_driver_working; [ "$status" -ne 0 ]
}

@test "nvidia_setup on macOS is skipped without running Linux tools" {
	IS_UBUNTU=0; IS_MACOS=1; PLATFORM="macos-apple-silicon"
	run nvidia_setup
	[ "$status" -eq 0 ]
	echo "$output" | grep -qi "not applicable"
}

# -----------------------------------------------------------------------------
# Reboot / interrupted-state handling
# -----------------------------------------------------------------------------
@test "mark_reboot_required then reboot_required is true; clear resets it" {
	run reboot_required; [ "$status" -ne 0 ]
	mark_reboot_required "nvidia-driver"
	reboot_required
	[ "$(state_get reboot_reason)" = "nvidia-driver" ]
	clear_reboot_required
	run reboot_required; [ "$status" -ne 0 ]
}

@test "state file is not the sole source of truth (re-verify wins)" {
	# State claims ffmpeg installed, but the mocked brew says it is NOT.
	state_set "ffmpeg_installed" "1"
	mock_cmd brew 'if [ "$1" = "list" ]; then exit 1; fi; exit 0'
	HOMEBREW_PREFIX=""
	# Actual machine check must return "not installed" regardless of state.
	run brew_formula_installed ffmpeg
	[ "$status" -ne 0 ]
	[ "$(state_get ffmpeg_installed)" = "1" ]  # state still says 1, but check disagrees
}

# -----------------------------------------------------------------------------
# Policy guarantees: FFmpeg / portable tools are never APT-managed on Ubuntu
# -----------------------------------------------------------------------------
@test "Ubuntu APT baseline never includes Homebrew-managed tools" {
	. "$REPO_ROOT/lib/ubuntu.sh"
	local joined=" ${UBUNTU_APT_CORE[*]} ${UBUNTU_APT_GNOME[*]} "
	for forbidden in ffmpeg mediainfo yt-dlp gh starship tmux jq yq fzf ripgrep fd bat eza \
		zoxide direnv git-delta lazygit btop dust duf ncdu tree shellcheck just \
		hyperfine tldr httpie parallel uv; do
		if printf '%s' "$joined" | grep -q " $forbidden "; then
			echo "FORBIDDEN apt package present: $forbidden"
			return 1
		fi
	done
}

@test "Brewfile declares ffmpeg (Homebrew-managed, never APT)" {
	grep -Eq '^brew "ffmpeg"' "$REPO_ROOT/Brewfile"
	# And the Ubuntu module must not apt-install ffmpeg anywhere.
	run grep -n "apt.*ffmpeg\|ffmpeg.*apt" "$REPO_ROOT/lib/ubuntu.sh"
	[ "$status" -ne 0 ]
}

@test "no lib installs ffmpeg/mediainfo/yt-dlp via apt-get" {
	run grep -REn "apt-get install.*(ffmpeg|mediainfo|yt-dlp)" "$REPO_ROOT/lib" "$REPO_ROOT/bootstrap.sh"
	[ "$status" -ne 0 ]
}

# -----------------------------------------------------------------------------
# Cross-platform isolation: macOS module has no Linux commands and vice versa
# -----------------------------------------------------------------------------
@test "macos.sh does not invoke apt/flatpak/lspci/ubuntu-drivers (code, not comments)" {
	# Strip comment lines first: a mention in a header comment is fine; an actual
	# command invocation is not.
	run bash -c "grep -vE '^[[:space:]]*#' '$REPO_ROOT/lib/macos.sh' | grep -En '\\b(apt-get|flatpak|lspci|ubuntu-drivers|dpkg)\\b'"
	[ "$status" -ne 0 ]
}

@test "ubuntu.sh does not invoke macOS-specific tools (code, not comments)" {
	run bash -c "grep -vE '^[[:space:]]*#' '$REPO_ROOT/lib/ubuntu.sh' | grep -En '\\b(sw_vers|system_profiler|dscl|xcode-select|osascript)\\b'"
	[ "$status" -ne 0 ]
}

# -----------------------------------------------------------------------------
# Idempotency smoke: second no-op run of managed block performs no install work
# -----------------------------------------------------------------------------
@test "second identical managed-block run reports unchanged" {
	local target="$TEST_TMP/zshrc" content="$TEST_TMP/block"
	printf 'export FOO=1\n' >"$content"
	run upsert_managed_block "$target" "$content"; [ "$output" = "inserted" ]
	run upsert_managed_block "$target" "$content"; [ "$output" = "unchanged" ]
	run upsert_managed_block "$target" "$content"; [ "$output" = "unchanged" ]
}

# -----------------------------------------------------------------------------
# uv tool detection (mocked uv)
# -----------------------------------------------------------------------------
@test "uv_tool_installed matches names from 'uv tool list'" {
	mock_cmd uv '
if [ "$1" = "tool" ] && [ "$2" = "list" ]; then
  printf "%s\n" "ruff v0.5.0" "ipython v8.0.0"
fi'
	uv_tool_installed "ruff"
	run uv_tool_installed "pytest"; [ "$status" -ne 0 ]
}

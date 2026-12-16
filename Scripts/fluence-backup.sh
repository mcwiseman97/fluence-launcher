#!/bin/zsh
# Fluence backup / restore.
#   fluence-backup.sh backup [out-dir]     -> encrypted .fluencebackup (prefs, app data, Keychain secrets, Brewfile)
#   fluence-backup.sh restore <file>       -> restores everything from a .fluencebackup
# Env overrides (for testing against scratch data): FB_HOME, FB_BUNDLE_ID, FB_SKIP_KEYCHAIN=1
set -euo pipefail
SELF=${0:A}

HOME_DIR="${FB_HOME:-$HOME}"
BUNDLE="${FB_BUNDLE_ID:-com.mcwiseman.FluenceLauncher}"
SUPPORT="$HOME_DIR/Library/Application Support"
APPDIRS=("Fluence Launcher" "Flow Dock")
PREFS=("$BUNDLE")
[[ -z ${FB_BUNDLE_ID:-} ]] && PREFS+=("com.mcwiseman.FlowDock")
# service|account
KEYS=(
  "com.mcwiseman.FluenceLauncher.ai|gemini"
  "com.mcwiseman.FluenceLauncher.canvas|access-token"
  "com.mcwiseman.FluenceLauncher.giphy|giphy-api-key"
  "com.mcwiseman.FluenceLauncher.wallhaven|wallhaven-api-key"
  "com.mcwiseman.FlowDock.ai|gemini"
  # The private key that signs Fluence's Sparkle updates (Scripts/release.sh). Without it, installed copies can't
  # take a new update; they would have to be reinstalled by hand.
  "https://sparkle-project.org|fluence-launcher"
)
SSL=/usr/bin/openssl   # ships with macOS, still there after a reset

die() { print -u2 "error: $*"; exit 1; }

ask_pass() {
  local p1 p2
  read -rs "p1?Backup password: "; print
  if [[ $1 == confirm ]]; then
    read -rs "p2?Repeat password: "; print
    [[ $p1 == $p2  ]] || die "passwords differ"
  fi
  [[ -n $p1 ]] || die "empty password"
  export FB_PASS="$p1"
}

running() { [[ -n ${FB_HOME:-} ]] && return 1; pgrep -x "Fluence Launcher" >/dev/null || pgrep -x "Flow Dock" >/dev/null; }

backup() {
  local out="${1:-$HOME_DIR/Desktop/Fluence-Backup}"
  running && die "quit Fluence Launcher and Flow Dock first (their database must be closed)"
  ask_pass confirm
  mkdir -p "$out"
  stage=$(mktemp -d); chmod 700 "$stage"; trap 'rm -rf "$stage"' EXIT
  mkdir -p "$stage/prefs" "$stage/support" "$stage/keychain"

  for d in $PREFS; do
    defaults export "$d" "$stage/prefs/$d.plist" 2>/dev/null || print "  (no prefs for $d)"
  done
  for d in $APPDIRS; do
    [[ -d "$SUPPORT/$d" ]] && ditto "$SUPPORT/$d" "$stage/support/$d"
  done
  if [[ -z ${FB_SKIP_KEYCHAIN:-} ]]; then
    print "Reading Keychain items (macOS may ask to allow access; choose Allow)..."
    for k in $KEYS; do
      local svc=${k%%|*} acct=${k##*|} v
      if v=$(security find-generic-password -s "$svc" -a "$acct" -w 2>/dev/null); then
        # A service may be a URL; its slashes are stored as %2F so it stays one file name.
        print -rn -- "$v" | base64 > "$stage/keychain/${svc//\//%2F}|$acct"
      else
        print "  (skipped $svc: not found)"
      fi
    done
  fi
  if command -v brew >/dev/null; then brew bundle dump --file="$stage/Brewfile" --force >/dev/null 2>&1 || true; fi
  cp "$SELF" "$stage/fluence-backup.sh"

  local file="$out/Fluence-Backup-$(date +%Y-%m-%d).fluencebackup"
  tar -C "$stage" -czf - . | $SSL enc -aes-256-cbc -pbkdf2 -iter 600000 -salt -pass env:FB_PASS -out "$file"
  chmod 600 "$file"
  cp "$SELF" "$out/fluence-backup.sh"; chmod +x "$out/fluence-backup.sh"
  cat > "$out/README.txt" <<EOF
Restore Fluence after a reset
1. Install Fluence Launcher (and Flow Dock) into /Applications, open it once, then QUIT it.
2. In Terminal:  zsh "<this folder>/fluence-backup.sh" restore "<this folder>/$(basename "$file")"
3. Enter the backup password. Preferences, app data and Keychain keys are restored.
4. Reopen Fluence. If macOS asks for Keychain access, choose Always Allow.
Optional: extracted Brewfile is at ~/Fluence-Restore/Brewfile; run: brew bundle --file ~/Fluence-Restore/Brewfile
Keep this folder somewhere that survives the reset (external drive / iCloud Drive).
EOF
  print "Backup written: $file ($(du -h "$file" | cut -f1))"
}

restore() {
  local file=${1:-}; [[ -f $file ]] || die "usage: restore <file.fluencebackup>"
  running && die "quit Fluence Launcher and Flow Dock first"
  ask_pass once
  stage=$(mktemp -d); chmod 700 "$stage"; trap 'rm -rf "$stage"' EXIT
  $SSL enc -d -aes-256-cbc -pbkdf2 -iter 600000 -pass env:FB_PASS -in "$file" | tar -C "$stage" -xzf - \
    || die "wrong password or damaged file"

  for p in "$stage"/prefs/*.plist(N); do
    defaults import "${${p:t}%.plist}" "$p"
  done
  killall cfprefsd 2>/dev/null || true
  mkdir -p "$SUPPORT"
  for d in "$stage"/support/*(/N); do
    ditto "$d" "$SUPPORT/${d:t}"
  done
  if [[ -z ${FB_SKIP_KEYCHAIN:-} ]]; then
    for f in "$stage"/keychain/*(N); do
      local name=${f:t} svc=${${f:t}%%|*} acct=${${f:t}##*|}
      svc=${svc//\%2F/\/}
      local acl=()
      [[ $svc == *FlowDock* && -d "/Applications/Flow Dock.app" ]] && acl=(-T "/Applications/Flow Dock.app")
      [[ $svc == *FluenceLauncher* && -d "/Applications/Fluence Launcher.app" ]] && acl=(-T "/Applications/Fluence Launcher.app")
      security add-generic-password -U -s "$svc" -a "$acct" -w "$(base64 -D < "$f")" $acl
    done
  fi
  if [[ -f $stage/Brewfile ]]; then mkdir -p "$HOME_DIR/Fluence-Restore"; cp "$stage/Brewfile" "$HOME_DIR/Fluence-Restore/Brewfile"; fi
  print "Restored. Reopen Fluence Launcher."
}

case "${1:-}" in
  backup) backup "${2:-}" ;;
  restore) restore "${2:-}" ;;
  *) die "usage: $0 backup [out-dir] | restore <file>" ;;
esac

#!/bin/bash
# Only run inside a disposable GitHub-hosted macOS runner.
set -eu -o pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted && $(uname -s) == Darwin ]] || exit 2
tool() { /bin/bash ./mac-setup.sh "$@"; }
dump() {
  defaults read -g AppleLanguages || true
  defaults read -g com.apple.swipescrolldirection 2>/dev/null || true
  defaults read com.apple.symbolichotkeys AppleSymbolicHotKeys 2>/dev/null || true
  tool status
}
test ! -e "$HOME/Library/Application Support/CodyMoon Mac Setup"
dump > "$RUNNER_TEMP/before.txt"
tool status
tool language
tool restore
echo "Language-only restore"
defaults read -g AppleLanguages
tool language scroll korean keys-swap
tool status | tee "$RUNNER_TEMP/swapped"
grep -q "메뉴 언어  ko" "$RUNNER_TEMP/swapped"
grep -q "스크롤  Windows" "$RUNNER_TEMP/swapped"
grep -q "기본 두벌식  추가됨" "$RUNNER_TEMP/swapped"
grep -q "이전 입력 소스  ⌘ Space" "$RUNNER_TEMP/swapped"
grep -q "Spotlight  ⌃ Space" "$RUNNER_TEMP/swapped"
tool language scroll korean keys-swap
tool keys-default
tool status | tee "$RUNNER_TEMP/default"
grep -q "이전 입력 소스  ⌃ Space" "$RUNNER_TEMP/default"
grep -q "Spotlight  ⌘ Space" "$RUNNER_TEMP/default"
tool restore
echo "After restore"
defaults read -g AppleLanguages
defaults read com.apple.symbolichotkeys AppleSymbolicHotKeys | grep -A9 '"60"' || true
defaults read com.apple.HIToolbox AppleEnabledInputSources || true
dump > "$RUNNER_TEMP/restored.txt"
diff -u "$RUNNER_TEMP/before.txt" "$RUNNER_TEMP/restored.txt"
echo 'PASS initial settings, repeated run, both shortcuts and restore'
tool scroll
defaults write -g com.apple.swipescrolldirection -bool true
if tool restore; then echo 'FAIL changed preference not detected'; exit 1; fi
test "$(defaults read -g com.apple.swipescrolldirection)" = 1
echo 'PASS independent edit preserved'
defaults write -g com.apple.swipescrolldirection -bool false
tool restore
if tool nonsense; then exit 1; fi

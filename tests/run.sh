#!/bin/zsh
# Runs every check. Uses made-up logins and made-up server answers only:
# no Keychain, no network, nothing read from or written to your real home folder.
#
#   tests/run.sh
set -euo pipefail
cd "${0:A:h}/.."

OUT="${TMPDIR:-/tmp}/ai-usage-bar-tests"
mkdir -p "$OUT"

echo "== 1. Source rules =="
fail=0
# The app may only look things up in the Keychain, never add, change or delete.
if grep -nE "SecItemAdd|SecItemUpdate|SecItemDelete|SecKeychain" Sources/*.swift | grep -v "^Sources/Keychain.swift:.*///"; then
  echo "FAIL: Keychain write call found"; fail=1
fi
# No login renewal of any kind.
if grep -nE "refresh_token|refreshToken|grant_type|oauth/token" Sources/*.swift; then
  echo "FAIL: login renewal code found"; fail=1
fi
# The only web addresses in the code.
urls=$(grep -ohE "https?://[A-Za-z0-9._/-]+" Sources/*.swift | sort -u)
expected=$'https://api.anthropic.com/api/oauth/usage\nhttps://chatgpt.com/backend-api/wham/usage\nhttps://github.com/WakeUpJeff-AI/mac-ai-usage-bar'
if [[ "$urls" != "$expected" ]]; then
  echo "FAIL: unexpected web addresses in Sources:"; echo "$urls"; fail=1
fi
# Nothing may be written into the other tools' folders: the only write calls are for the log and the state file.
writes=$(grep -nE "\.write\(|createDirectory|removeItem|setAttributes|createFile|moveItem|copyItem" Sources/*.swift | grep -vE "standardError|^Sources/(main|Preview)\.swift" || true)
badwrites=$(echo "$writes" | grep -vE "Paths\.(logFile|stateFile|appSupport)|url\.deletingLastPathComponent|to: url\)|h\.write\(contentsOf" || true)
if [[ -n "$badwrites" ]]; then
  echo "FAIL: unexpected file writes:"; echo "$badwrites"; fail=1
fi
# No child processes.
if grep -nE "Process\(\)|NSTask|posix_spawn|system\(" Sources/*.swift; then
  echo "FAIL: child process code found"; fail=1
fi
[[ $fail == 0 ]] && echo "ok"

echo "== 2. Behaviour (fixtures) =="
SOURCES=(${(f)"$(ls Sources/*.swift | grep -v '/main.swift$')"})
swiftc -swift-version 5 -Onone $SOURCES tests/main.swift -o "$OUT/run-tests" \
  -framework AppKit -framework CoreServices -framework Security -framework ServiceManagement -framework UserNotifications
"$OUT/run-tests" "$PWD/tests/fixtures" || fail=1

if [[ -x "build/AI Usage Bar.app/Contents/MacOS/ai-usage-bar" ]]; then
  echo "== 3. Built app =="
  BIN="build/AI Usage Bar.app/Contents/MacOS/ai-usage-bar"
  if nm -u "$BIN" 2>/dev/null | grep -E "SecItemAdd|SecItemUpdate|SecItemDelete|SecKeychain"; then
    echo "FAIL: the built app links a Keychain write function"; fail=1
  else
    echo "ok: the only Keychain function linked is $(nm -u "$BIN" 2>/dev/null | grep -o 'SecItem[A-Za-z]*' | sort -u | tr '\n' ' ')"
  fi
  if nm -u "$BIN" 2>/dev/null | grep -iE "WebKit|WKWeb|NWListener|nw_listener"; then
    echo "FAIL: web view or network listener linked"; fail=1
  fi
fi

[[ $fail == 0 ]] && echo "ALL OK" || { echo "SOMETHING FAILED"; exit 1; }

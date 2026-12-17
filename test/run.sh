#!/bin/bash
# Checks the download strategy and `brew jobsearch-key` with a fake server in place of the edge check (no AWS).
set -u
cd "$(dirname "$0")/.." || exit 1

URL="http://127.0.0.1:8765/jobsearch/job_search_agent-1.2.0-py3-none-any.whl"
VALID="AAAAAAAAAAAAAAAAbbbbbbbb_-_-_-_-"
WRONG="ZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZ"
NO_KEY="No download key. Ask Rowena for your key, then run: brew jobsearch-key"
REFUSED="Your download key was refused. Ask Rowena for a new key."
MISSING="Your download key is good, but the server has no file for this version. Tell Rowena."

work=$(mktemp -d)
python3 -I test/fake_server.py 8765 "$VALID" "$work/server.log" "http://127.0.0.1:8766/jobsearch/other.whl" &
server=$!
python3 -I test/fake_server.py 8766 "$VALID" "$work/other.log" &
other=$!
trap 'kill "$server" "$other" 2>/dev/null; rm -rf "$work"' EXIT
sleep 1

passed=0
failed=0
expect() { # expect <name> <command...>: the command must succeed
  local name=$1
  shift
  if "$@"; then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
    echo "FAIL: $name"
    printf '%s\n' "${out:-}" | sed 's/^/    | /' # the brew output of the check
  fi
}

make_home() { # make_home <name> [key]
  mkdir -p "$work/$1/.config/jobsearch"
  if [ $# -eq 2 ]; then
    printf 'X-Jobsearch-Key: %s\n' "$2" >"$work/$1/.config/jobsearch/download-key"
    chmod 600 "$work/$1/.config/jobsearch/download-key"
  fi
}

in_home() { # in_home <name> <brew arguments...>
  local home=$1
  shift
  HOME="$work/$home" HOMEBREW_CACHE="$work/$home/cache" HOMEBREW_NO_AUTO_UPDATE=1 brew "$@" 2>&1
}

mode() {
  python3 -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$1"
}

make_home nokey
out=$(in_home nokey ruby test/fetch_check.rb "$URL")
expect "no key: the message" grep -qF "$NO_KEY" <<<"$out"
expect "no key: no request" test ! -s "$work/server.log"

make_home wrong "$WRONG"
out=$(in_home wrong ruby test/fetch_check.rb "$URL")
expect "wrong key: the message" grep -qF "$REFUSED" <<<"$out"

make_home valid "$VALID"
out=$(in_home valid ruby -v test/fetch_check.rb "$URL")
expect "valid key: the file" grep -qF "OK job_search_agent-1.2.0-py3-none-any.whl" <<<"$out"
expect "valid key: not in the output" test "$(grep -cF "$VALID" <<<"$out")" -eq 0

make_home verbose "$VALID"
out=$(in_home verbose ruby test/fetch_check.rb "$URL" verbose-debug)
expect "verbose and debug: the curl command line prints" grep -qF "@$work/verbose/.config/jobsearch/download-key" <<<"$out"
expect "verbose and debug: the key is not in it" test "$(grep -cF "$VALID" <<<"$out")" -eq 0

BROKEN="http://127.0.0.1:8765/jobsearch/job_search_agent-1.2.0-broken-py3-none-any.whl"
out=$(HOMEBREW_CURL_VERBOSE=1 in_home valid ruby test/fetch_check.rb "$BROKEN")
expect "curl verbose: the error has the request headers" grep -qF "> X-Jobsearch-Key: " <<<"$out"
expect "curl verbose: the key is not in the error" test "$(grep -cF "$VALID" <<<"$out")" -eq 0

REDIRECT="http://127.0.0.1:8765/jobsearch/job_search_agent-1.2.0-redirect-py3-none-any.whl"
out=$(in_home valid ruby test/fetch_check.rb "$REDIRECT")
expect "redirect: the download stops" grep -qF "Maximum (0) redirects followed" <<<"$out"
expect "redirect: the other host gets no request" test ! -s "$work/other.log"

for code in 403 404; do # S3 answers a missing file with 403 (no s3:ListBucket) or 404; the edge answers a bad key with 401
  out=$(in_home valid ruby test/fetch_check.rb "http://127.0.0.1:8765/jobsearch/job_search_agent-1.2.0-missing$code-py3-none-any.whl")
  expect "missing file ($code): the message" grep -qF "$MISSING" <<<"$out"
  expect "missing file ($code): not the refused message" test "$(grep -cF "$REFUSED" <<<"$out")" -eq 0
done

make_home cmd
key_file="$work/cmd/.config/jobsearch/download-key"
out=$(printf '%s\n' "$VALID" | in_home cmd ruby test/key_command_check.rb)
expect "key command: executable (brew runs only executable tap commands)" test -x cmd/jobsearch-key.rb
expect "key command: executable in git" test "$(git ls-files -s cmd/jobsearch-key.rb | cut -d ' ' -f 1)" = 100755
expect "key command: the next step names the full formula" grep -qF "Next: brew install rutgoff/jobsearch-agent/jobsearch" <<<"$out"
expect "key command: the header line" test "$(cat "$key_file")" = "X-Jobsearch-Key: $VALID"
expect "key command: mode 600" test "$(mode "$key_file")" = "0o600"

chmod 644 "$key_file"
printf '%s\n' "$VALID" | in_home cmd ruby test/key_command_check.rb >/dev/null
expect "key command: mode 600 again" test "$(mode "$key_file")" = "0o600"

out=$(printf 'short\n' | in_home cmd ruby test/key_command_check.rb)
status=$?
expect "bad key: the message" grep -qF "That is not a download key" <<<"$out"
expect "bad key: exit 1" test "$status" -eq 1
expect "bad key: the file stays" test "$(cat "$key_file")" = "X-Jobsearch-Key: $VALID"

steps=$(grep -E '^[[:space:]]*brew (tap|trust|jobsearch-key|install)( |$)' README.md | awk '{print $1, $2}' | tr '\n' ',')
expect "README: tap, trust, key, install" test "$steps" = "brew tap,brew trust,brew jobsearch-key,brew install,"

unpinned=$(grep -hE '^[[:space:]]*(- )?uses: ' .github/workflows/*.yml | grep -cvE '@[0-9a-f]{40}([[:space:]]|$)')
expect "CI: every action pinned to a commit" test "$unpinned" -eq 0

expect "formula: keeps @rpath dylib IDs (prebuilt wheels lack header room)" grep -qE '^[[:space:]]*preserve_rpath$' Formula/jobsearch.rb
mkdir -p "$work/keg/.brew"
cp Formula/jobsearch.rb "$work/keg/.brew/jobsearch.rb"
# HOMEBREW_DEVELOPER lets Homebrew load a formula file outside a tap or the Cellar.
out=$(HOMEBREW_DEVELOPER=1 HOMEBREW_NO_AUTO_UPDATE=1 brew ruby test/keg_copy_check.rb "$work/keg/.brew/jobsearch.rb" 2>&1)
expect "formula: the keg copy loads and keeps preserve_rpath (Homebrew reads it there)" test "$out" = "preserve_rpath true"
expect "formula: uv comes from PyPI by hash (no uv formula dependency)" test "$(grep -c 'depends_on "uv"' Formula/jobsearch.rb)" -eq 0
expect "formula: the uv bootstrap checks hashes, wheels only" grep -qF -- '"--only-binary", ":all:", "--require-hashes"' Formula/jobsearch.rb

# Intel Macs are not supported (2026-12-17): macOS needs arm64, Linux keeps any architecture.
out=$(HOMEBREW_DEVELOPER=1 HOMEBREW_NO_AUTO_UPDATE=1 brew ruby -e 'require "formula"; puts Formulary.from_path(Pathname(ARGV[0])).requirements.grep(ArchRequirement).map(&:arch)' "$PWD/Formula/jobsearch.rb" 2>&1)
if [ "$(uname -s)" = Darwin ]; then want=arm64; else want=""; fi
expect "formula: macOS needs arm64; Linux has no architecture requirement" test "$out" = "$want"
expect "formula: no Intel pins" test "$(grep -cE 'Hardware::CPU.intel|intel_pins|grep_v' Formula/jobsearch.rb)" -eq 0
pins_py='import importlib.util as u; s = u.spec_from_file_location("p", "test/check_pins.py"); m = u.module_from_spec(s); s.loader.exec_module(m); print(m.wrong_pins({"pymupdf": "2.2"}, {"pymupdf": "1.27.2.3"}))'
expect "pin check: each difference from a pin is wrong (no exceptions)" test "$(python3 -I -c "$pins_py" 2>&1)" = "['pymupdf 1.27.2.3 (pinned 2.2)']"
expect "pin check: no Intel exceptions" test "$(grep -ciE 'intel|x86_64' test/check_pins.py)" -eq 0
expect "CI: the runners are macos-15 and ubuntu-latest" grep -qF "os: [macos-15, ubuntu-latest]" .github/workflows/tests.yml
expect "CI: no Intel step" test "$(grep -ciE 'intel|X64' .github/workflows/tests.yml)" -eq 0
expect "README and GUIDE: a Mac with Apple silicon, no Intel" test "$(grep -c 'A Mac with Apple silicon (M1 or later) or a Linux computer. Intel Macs are not supported.' README.md GUIDE.md | grep -c ':1$')" -eq 2
expect "README and GUIDE: no other Intel text" test "$(grep -ci 'intel' README.md GUIDE.md | awk -F: '{s += $2} END {print s}')" -eq 2

old_tap=$(grep -rnE 'rutgoff/jobsearch([^-]|$)' README.md GUIDE.md cmd lib Formula .github test/check_pins.py | wc -l | tr -d ' ')
expect "names: no file names the old tap rutgoff/jobsearch" test "$old_tap" -eq 0
short=$(grep -rnE 'brew (install|upgrade|uninstall|test|--prefix|--cache) jobsearch([^-]|$)' README.md GUIDE.md cmd .github test/check_pins.py | wc -l | tr -d ' ')
expect "names: brew commands use the full formula name" test "$short" -eq 0
expect "README: the last step links the tester guide" grep -qF "[GUIDE.md](GUIDE.md)" README.md

# `brew style` on the whole tap also runs shellcheck --enable=all, shfmt, and actionlint; this script does not pass them.
style=$(sed -n 's/^[[:space:]]*brew style //p' .github/workflows/tests.yml)
expect "CI: brew style gets only the Ruby paths" test "$style" = "lib cmd Formula test/fetch_check.rb test/key_command_check.rb test/keg_copy_check.rb"

echo "$passed passed, $failed failed"
test "$failed" -eq 0

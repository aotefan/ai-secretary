#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/fake-bin" "$TMP/assets" "$TMP/release/llama-b10976"
printf 'verified-runtime\n' > "$TMP/release/llama-b10976/runtime-library"
cat > "$TMP/release/llama-b10976/llama-mtmd-cli" <<'FAKE_RUNTIME'
#!/bin/bash
[[ -f "$(dirname "$0")/runtime-library" ]] || exit 134
printf 'verified-runtime\n'
FAKE_RUNTIME
chmod +x "$TMP/release/llama-b10976/llama-mtmd-cli"
tar -czf "$TMP/runtime.tar.gz" -C "$TMP/release" .
truncate -s 11149629 "$TMP/runtime.tar.gz"
export RUNTIME_FIXTURE="$TMP/runtime.tar.gz"

cat > "$TMP/fake-bin/curl" <<'FAKE_CURL'
#!/bin/bash
set -euo pipefail
printf '%s\n' "$*" >> "$CALLS"
url="${@: -1}"
if [[ " $* " == *" -I "* ]]; then
    if [[ "$url" == *github.com* ]]; then
        case "$CASE" in
            over) size=39093633 ;;
            overflow) size=9223372036854775807 ;;
            leading_zero) size=010 ;;
            wrong_runtime_head) size=11149630 ;;
            missing) printf 'HTTP/2 200\r\n\r\n'; exit 0 ;;
            *) size="$(stat -f%z "$RUNTIME_FIXTURE")" ;;
        esac
    elif [[ "$url" == *Q3_K_M.gguf ]]; then
        if [[ "$CASE" == wrong_model_head ]]; then size=261435905; else size=261435904; fi
    else
        size=199470464
    fi
    printf 'HTTP/2 200\r\nContent-Length: %s\r\n\r\n' "$size"
    exit 0
fi
output=''
while (($#)); do
    if [[ "$1" == '--output' ]]; then output="$2"; shift 2; else shift; fi
done
[[ -n "$output" ]]
cp "$RUNTIME_FIXTURE" "$output"
if [[ "$CASE" == wrong_body ]]; then printf x >> "$output"; fi
FAKE_CURL
cat > "$TMP/fake-bin/shasum" <<'FAKE_SHA'
#!/bin/bash
set -euo pipefail
file="${@: -1}"
if [[ "$CASE" == mismatch ]]; then hash=0000000000000000000000000000000000000000000000000000000000000000
elif [[ "$file" == *Q3_K_M.gguf* ]]; then hash=3b5b0f544e445b8a841c50951f77c7a1e50f0afad5f8ab63faa8e18d9c30b5da
elif [[ "$file" == *mmproj-f16.gguf* ]]; then hash=b9fb958ad12365ddb1a502e187bee9ccc74e9b10c020302a3253c758f87fdfef
else hash=a85c95ca6f5aa38c32f8ad470dba2b660e861f05a30d681b77e2bbe3bb2f5dab
fi
printf '%s  %s\n' "$hash" "$file"
FAKE_SHA
chmod +x "$TMP/fake-bin/curl" "$TMP/fake-bin/shasum"
export PATH="$TMP/fake-bin:$PATH" MEDIA_BENCHMARK_DIR="$TMP/assets" CALLS="$TMP/calls"

fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
assert_no_body() { ! grep -v ' -I ' "$CALLS" >/dev/null || fail 'body request before successful aggregate HEAD guard'; }

: > "$CALLS"
export CASE=over
if bash "$ROOT/Tools/MediaBenchmark/download-assets.sh" > "$TMP/output" 2>&1; then fail 'over-budget HEAD accepted'; fi
grep -q '500000001' "$TMP/output" || fail 'missing measured over-budget total'
[[ $(wc -l < "$CALLS" | tr -d ' ') == 3 ]] || fail 'did not HEAD all three URLs'
grep -q 'releases/download/b10976/llama-b10976-bin-macos-arm64.tar.gz' "$CALLS" || fail 'wrong runtime URL'
grep -q 'resolve/79dfd03ccc8b6ec5c4c3465086b37b88c4b05e66/SmolVLM2-500M-Video-Instruct-Q3_K_M.gguf' "$CALLS" || fail 'wrong model URL'
grep -q 'resolve/79dfd03ccc8b6ec5c4c3465086b37b88c4b05e66/SmolVLM2-500M-Video-Instruct-mmproj-f16.gguf' "$CALLS" || fail 'wrong projector URL'
assert_no_body

for invalid_case in overflow leading_zero wrong_runtime_head; do
    : > "$CALLS"
    export CASE="$invalid_case"
    if bash "$ROOT/Tools/MediaBenchmark/download-assets.sh" > "$TMP/output" 2>&1; then fail 'invalid or unbounded Content-Length accepted'; fi
    assert_no_body
done

: > "$CALLS"
export CASE=missing
if bash "$ROOT/Tools/MediaBenchmark/download-assets.sh" > "$TMP/output" 2>&1; then fail 'missing Content-Length accepted'; fi
assert_no_body

: > "$CALLS"
export CASE=wrong_model_head
if bash "$ROOT/Tools/MediaBenchmark/download-assets.sh" > "$TMP/output" 2>&1; then fail 'changed model length accepted'; fi
[[ $(wc -l < "$CALLS" | tr -d ' ') == 3 ]] || fail 'did not HEAD all three before model length rejection'
assert_no_body

: > "$CALLS"
export CASE=mismatch
if bash "$ROOT/Tools/MediaBenchmark/download-assets.sh" > "$TMP/output" 2>&1; then fail 'bad checksum accepted'; fi
[[ ! -e "$TMP/assets/llama-b10976-bin-macos-arm64.tar.gz.partial" ]] || fail 'new partial retained after checksum mismatch'
[[ ! -e "$TMP/assets/llama-b10976-bin-macos-arm64.tar.gz" ]] || fail 'bad archive promoted'

: > "$CALLS"
export CASE=wrong_body
if bash "$ROOT/Tools/MediaBenchmark/download-assets.sh" > "$TMP/output" 2>&1; then fail 'wrong body size accepted'; fi
[[ ! -e "$TMP/assets/llama-b10976-bin-macos-arm64.tar.gz.partial" ]] || fail 'new partial retained after size mismatch'

printf 'other process' > "$TMP/assets/llama-b10976-bin-macos-arm64.tar.gz.partial"
: > "$CALLS"
export CASE=valid
if bash "$ROOT/Tools/MediaBenchmark/download-assets.sh" > "$TMP/output" 2>&1; then fail 'preexisting partial was overwritten'; fi
[[ "$(< "$TMP/assets/llama-b10976-bin-macos-arm64.tar.gz.partial")" == 'other process' ]] || fail 'preexisting partial was deleted or changed'
rm "$TMP/assets/llama-b10976-bin-macos-arm64.tar.gz.partial"

export CASE=valid
mkdir -p "$TMP/assets/models" "$TMP/assets/bin"
cp "$RUNTIME_FIXTURE" "$TMP/assets/llama-b10976-bin-macos-arm64.tar.gz"
truncate -s 261435904 "$TMP/assets/models/SmolVLM2-500M-Video-Instruct-Q3_K_M.gguf"
truncate -s 199470464 "$TMP/assets/models/SmolVLM2-500M-Video-Instruct-mmproj-f16.gguf"
printf '#!/bin/sh\n' > "$TMP/assets/bin/llama-mtmd-cli"
printf 'preserve me' > "$TMP/assets/bin/unrelated"
chmod +x "$TMP/assets/bin/llama-mtmd-cli"
: > "$CALLS"
bash "$ROOT/Tools/MediaBenchmark/download-assets.sh" > "$TMP/output" 2>&1 || fail 'valid existing assets not reused'
assert_no_body
[[ "$("$TMP/assets/bin/llama-mtmd-cli")" == 'verified-runtime' ]] || fail 'installed public CLI cannot use sibling runtime library'
[[ "$(< "$TMP/assets/bin/unrelated")" == 'preserve me' ]] || fail 'unrelated bin file changed'

printf 'PASS: aggregate guard, lengths, partial ownership, existing reuse\n'

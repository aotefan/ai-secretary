#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/assets/bin" "$TMP/assets/models"
export MEDIA_BENCHMARK_DIR="$TMP/assets"
printf '\x89PNG\r\n\x1a\n' > "$TMP/crop.png"
truncate -s 261435904 "$TMP/assets/models/SmolVLM2-500M-Video-Instruct-Q3_K_M.gguf"
truncate -s 199470464 "$TMP/assets/models/SmolVLM2-500M-Video-Instruct-mmproj-f16.gguf"
mkdir -p "$TMP/fake-bin"
cat > "$TMP/fake-bin/shasum" <<'FAKE_SHA'
#!/bin/bash
if [[ "${@: -1}" == *Q3_K_M.gguf ]]; then
    hash=3b5b0f544e445b8a841c50951f77c7a1e50f0afad5f8ab63faa8e18d9c30b5da
elif [[ "${@: -1}" == *mmproj-f16.gguf ]]; then
    hash=b9fb958ad12365ddb1a502e187bee9ccc74e9b10c020302a3253c758f87fdfef
elif [[ "${BAD_ARCHIVE:-0}" == 1 ]]; then
    hash=0000000000000000000000000000000000000000000000000000000000000000
else
    hash=a85c95ca6f5aa38c32f8ad470dba2b660e861f05a30d681b77e2bbe3bb2f5dab
fi
printf '%s  %s\n' "$hash" "${@: -1}"
FAKE_SHA
chmod +x "$TMP/fake-bin/shasum"
export PATH="$TMP/fake-bin:$PATH"
cat > "$TMP/assets/bin/llama-mtmd-cli" <<'FAKE_CLASSIFIER'
#!/bin/bash
set -euo pipefail
printf '%s\n' "$*" > "$ARGS"
for argument in "$@"; do
    [[ "$argument" != '-st' ]] || { echo 'error: invalid argument: -st' >&2; exit 1; }
done
printf '%s' "$MODEL_OUTPUT"
exit "${MODEL_EXIT:-0}"
FAKE_CLASSIFIER
chmod +x "$TMP/assets/bin/llama-mtmd-cli"
export ARGS="$TMP/args"
export MODEL_OUTPUT='{"kind":"image","explanation":"synthetic crop"}'
if bash "$ROOT/Tools/MediaBenchmark/classify.sh" "$TMP/crop.png" > "$TMP/output" 2>&1; then
    echo 'FAIL: executable without verified archive accepted' >&2; exit 1
fi
[[ ! -e "$ARGS" ]] || { echo 'FAIL: unverified executable ran' >&2; exit 1; }
mkdir -p "$TMP/release"
cp "$TMP/assets/bin/llama-mtmd-cli" "$TMP/release/llama-mtmd-cli"
tar -czf "$TMP/assets/llama-b10976-bin-macos-arm64.tar.gz" -C "$TMP/release" .
truncate -s 11149630 "$TMP/assets/llama-b10976-bin-macos-arm64.tar.gz"
if bash "$ROOT/Tools/MediaBenchmark/classify.sh" "$TMP/crop.png" > "$TMP/output" 2>&1; then
    echo 'FAIL: wrong runtime archive size accepted' >&2; exit 1
fi
[[ ! -e "$ARGS" ]] || { echo 'FAIL: wrong-size runtime ran' >&2; exit 1; }
truncate -s 11149629 "$TMP/assets/llama-b10976-bin-macos-arm64.tar.gz"
printf '#!/bin/sh\ntouch "$UNTRUSTED_RAN"\n' > "$TMP/assets/bin/llama-mtmd-cli"
export UNTRUSTED_RAN="$TMP/untrusted-ran" BAD_ARCHIVE=1
if bash "$ROOT/Tools/MediaBenchmark/classify.sh" "$TMP/crop.png" > "$TMP/output" 2>&1; then
    echo 'FAIL: invalid runtime archive accepted' >&2; exit 1
fi
[[ ! -e "$UNTRUSTED_RAN" ]] || { echo 'FAIL: unverified executable ran' >&2; exit 1; }
export BAD_ARCHIVE=0

check_kind() {
    local expected="$1"
    local actual
    actual="$(bash "$ROOT/Tools/MediaBenchmark/classify.sh" "$TMP/crop.png")"
    printf '%s' "$actual" | /usr/bin/python3 -c 'import json,sys; x=json.load(sys.stdin); assert x["kind"]==sys.argv[1] and x["source"]=="offlineVLM" and "authorizesTextOCR" not in x and "confidence" not in x' "$expected"
}

export MODEL_OUTPUT='{"kind":"image","explanation":"synthetic crop"}'
check_kind image
export MODEL_EXIT=17
if bash "$ROOT/Tools/MediaBenchmark/classify.sh" "$TMP/crop.png" > "$TMP/output" 2>&1; then
    echo 'FAIL: runtime failure accepted as a prediction' >&2; exit 1
fi
export MODEL_EXIT=0
mkfifo -m 600 "$TMP/crop.fifo"
actual="$(bash "$ROOT/Tools/MediaBenchmark/classify.sh" --image "$TMP/crop.fifo")"
printf '%s' "$actual" | /usr/bin/python3 -c 'import json,sys; assert json.load(sys.stdin)["kind"]=="image"'
[[ ! -e "$UNTRUSTED_RAN" ]] || { echo 'FAIL: preexisting executable ran' >&2; exit 1; }
grep -q -- '--image' "$ARGS" || { echo 'FAIL: image argument missing' >&2; exit 1; }
grep -q -- '--mmproj' "$ARGS" || { echo 'FAIL: projector argument missing' >&2; exit 1; }

export MODEL_OUTPUT='{"kind":'
check_kind unknown
export MODEL_OUTPUT='{"kind":"unknownMedia","explanation":"legacy"}'
check_kind unknown
export MODEL_OUTPUT='{"kind":"text_message","explanation":"synthetic crop","confidence":0.99}'
check_kind unknown

for kind in text_message image video file link_card mini_program sticker voice system_message merged_chat_record quoted_message unknown; do
    export MODEL_OUTPUT="{\"kind\":\"$kind\",\"explanation\":\"synthetic crop\"}"
    check_kind "$kind"
done
printf 'PASS: exact labels, malformed output, offline-only metadata\n'

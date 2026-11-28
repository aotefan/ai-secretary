#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MANIFEST="$ROOT/Tools/MediaBenchmark/model-manifest.json"
ASSETS="${MEDIA_BENCHMARK_DIR:-$ROOT/.media-benchmark}"
active_partial=''
stage=''
active_runtime=''
active_wrapper=''
cleanup() {
    [[ -z "$active_partial" ]] || rm -f "$active_partial"
    [[ -z "$stage" ]] || rm -rf "$stage"
    [[ -z "$active_runtime" ]] || rm -rf "$active_runtime"
    [[ -z "$active_wrapper" ]] || rm -f "$active_wrapper"
}
trap cleanup EXIT
fail() { printf 'Download guard: %s\n' "$*" >&2; exit 1; }

names=() urls=() expected_sizes=() hashes=() lengths=()
while IFS=$'\t' read -r name url expected hash; do
    names+=("$name") urls+=("$url") expected_sizes+=("$expected") hashes+=("$hash")
done < <(/usr/bin/python3 - "$MANIFEST" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as file:
    manifest = json.load(file)
for asset in manifest["assets"]:
    print("\t".join((asset["name"], asset["url"], str(asset["bytes"] or 0), asset["sha256"])))
PY
)
[[ ${#names[@]} -eq 3 ]] || fail 'manifest must contain exactly three assets'

total=0
for i in 0 1 2; do
    headers="$(curl -f -s -S -L -I -- "${urls[$i]}")" || fail "HEAD unavailable: ${urls[$i]}"
    length="$(printf '%s\n' "$headers" | /usr/bin/python3 -c '
import re, sys
blocks = re.split(r"\r?\n\r?\n", sys.stdin.read())
final = next((block for block in reversed(blocks) if block.startswith("HTTP/")), "")
values = re.findall(r"(?im)^content-length:\s*([0-9]+)\s*$", final)
if len(values) != 1:
    sys.exit(1)
print(values[0])
')" || fail "missing or invalid final Content-Length: ${names[$i]}"
    [[ "$length" =~ ^(0|[1-9][0-9]*)$ ]] || fail "noncanonical Content-Length: ${names[$i]}"
    [[ ${#length} -le 9 ]] && (( length <= 500000000 )) || fail "Content-Length $length exceeds 500000000: ${names[$i]}; no bodies downloaded"
    lengths+=("$length")
    total=$((total + length))
done
budget="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["budget_bytes"])' "$MANIFEST")"
printf 'Pinned download total: %s bytes (limit %s)\n' "$total" "$budget"
(( total <= budget )) || fail "aggregate Content-Length $total exceeds $budget; no bodies downloaded"
for i in 0 1 2; do
    [[ "${lengths[$i]}" -eq "${expected_sizes[$i]}" ]] || fail "unexpected Content-Length for ${names[$i]}: ${lengths[$i]} (pinned ${expected_sizes[$i]})"
done

mkdir -p "$ASSETS/models"
for i in 0 1 2; do
    if (( i == 0 )); then target="$ASSETS/${names[$i]}"; else target="$ASSETS/models/${names[$i]}"; fi
    if [[ -e "$target" ]]; then
        file="$target"
    else
        partial="$target.partial"
        [[ ! -e "$partial" ]] || fail "partial already exists: $partial"
        (set -C; : > "$partial") || fail "partial already exists: $partial"
        active_partial="$partial"
        curl -f -s -S -L --max-filesize "${lengths[$i]}" --output "$active_partial" -- "${urls[$i]}" || fail "body download failed: ${names[$i]}"
        file="$active_partial"
    fi
    size="$(stat -f%z "$file")"
    [[ "$size" -eq "${lengths[$i]}" ]] || fail "wrong size for ${names[$i]}: $size (expected ${lengths[$i]})"
    actual="$(shasum -a 256 "$file")"
    actual="${actual%% *}"
    [[ "$actual" == "${hashes[$i]}" ]] || fail "SHA-256 mismatch for ${names[$i]}"
    if [[ -n "$active_partial" ]]; then
        mv "$active_partial" "$target"
        active_partial=''
    fi
done

stage="$(mktemp -d "$ASSETS/runtime-b10976.partial.XXXXXX")"
source "$ROOT/Tools/MediaBenchmark/prepare-runtime.sh"
prepare_runtime
runtime_cli_relative="${runtime_cli#"$stage"/}"
runtime="$ASSETS/runtime-b10976.${stage##*.}"
[[ ! -e "$runtime" && ! -L "$runtime" ]] || fail 'runtime installation path already exists'
mv "$stage" "$runtime"
stage=''
active_runtime="$runtime"
mkdir -p "$ASSETS/bin"
[[ ! -d "$ASSETS/bin/llama-mtmd-cli" ]] || fail 'runtime binary path is a directory'
active_wrapper="$(mktemp "$ASSETS/bin/llama-mtmd-cli.partial.XXXXXX")"
printf '#!/bin/bash\nexec %q "$@"\n' "$runtime/$runtime_cli_relative" > "$active_wrapper"
chmod +x "$active_wrapper"
mv -f "$active_wrapper" "$ASSETS/bin/llama-mtmd-cli"
active_wrapper=''
active_runtime=''
printf 'Verified offline benchmark assets in %s\n' "$ASSETS"

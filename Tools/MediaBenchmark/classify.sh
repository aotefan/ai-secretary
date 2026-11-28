#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ASSETS="${MEDIA_BENCHMARK_DIR:-$ROOT/.media-benchmark}"
if [[ $# -eq 2 && "$1" == --image ]]; then shift; fi
[[ $# -eq 1 && ( -f "$1" || -p "$1" ) ]] || { printf 'Usage: classify.sh [--image] crop\n' >&2; exit 2; }
crop="$1"
model="$ASSETS/models/SmolVLM2-500M-Video-Instruct-Q3_K_M.gguf"
projector="$ASSETS/models/SmolVLM2-500M-Video-Instruct-mmproj-f16.gguf"
fail() { printf 'Runtime guard: %s\n' "$*" >&2; exit 1; }
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
source "$ROOT/Tools/MediaBenchmark/prepare-runtime.sh"
prepare_runtime

verify_model() {
    local file="$1" expected_size="$2" expected_hash="$3" actual
    [[ -f "$file" && "$(stat -f%z "$file")" -eq "$expected_size" ]] || return 1
    actual="$(shasum -a 256 "$file")"
    [[ "${actual%% *}" == "$expected_hash" ]]
}
verify_model "$model" 261435904 3b5b0f544e445b8a841c50951f77c7a1e50f0afad5f8ab63faa8e18d9c30b5da || { echo 'Model file failed verification' >&2; exit 1; }
verify_model "$projector" 199470464 b9fb958ad12365ddb1a502e187bee9ccc74e9b10c020302a3253c758f87fdfef || { echo 'Projector file failed verification' >&2; exit 1; }

prompt='Classify this single WeChat message crop by visual appearance. Return exactly one JSON object with only "kind" and "explanation". kind must be exactly one of: text_message, image, video, file, link_card, mini_program, sticker, voice, system_message, merged_chat_record, quoted_message, unknown. A merged chat record contains multiple embedded messages; a quoted message contains a nested quoted/replied message. These are not plain text messages. explanation must be a short local diagnostic. If uncertain, use unknown. Do not transcribe text or return a confidence score.'
if output="$("$runtime_cli" -m "$model" --mmproj "$projector" --image "$crop" -p "$prompt" -n 128 2>/dev/null)"; then
    :
else
    echo 'Runtime failed; no prediction recorded (FIFO decoding may be unsupported)' >&2
    exit 1
fi
printf '%s' "$output" | /usr/bin/python3 -c '
import json, sys
allowed = {"text_message", "image", "video", "file", "link_card", "mini_program", "sticker", "voice", "system_message", "merged_chat_record", "quoted_message", "unknown"}
try:
    value = json.load(sys.stdin)
    if not isinstance(value, dict) or set(value) != {"kind", "explanation"}:
        raise ValueError("unexpected fields")
    if value["kind"] not in allowed or not isinstance(value["explanation"], str):
        raise ValueError("invalid prediction")
    if not value["explanation"].strip() or len(value["explanation"]) > 200:
        raise ValueError("invalid explanation")
except (ValueError, TypeError, json.JSONDecodeError):
    value = {"kind": "unknown", "explanation": "No valid single JSON prediction"}
print(json.dumps({"kind": value["kind"], "explanation": value["explanation"], "source": "offlineVLM"}, ensure_ascii=False))
'

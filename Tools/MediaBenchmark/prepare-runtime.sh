#!/bin/bash

# Sourced by the downloader and classifier; the caller owns and cleans stage.
prepare_runtime() {
    local archive expected_size expected_hash size actual
    IFS=$'\t' read -r archive expected_size expected_hash < <(/usr/bin/python3 - "$ROOT/Tools/MediaBenchmark/model-manifest.json" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as file:
    asset = json.load(file)["assets"][0]
print("\t".join((asset["name"], str(asset["bytes"]), asset["sha256"])))
PY
)
    archive="$ASSETS/$archive"
    [[ -f "$archive" ]] || fail 'missing pinned runtime archive; run download-assets.sh first'
    size="$(stat -f%z "$archive")"
    (( size > 0 && size <= 39093632 )) || fail 'runtime archive exceeds remaining download budget'
    (( size == expected_size )) || fail 'runtime archive size mismatch'
    actual="$(shasum -a 256 "$archive")"
    [[ "${actual%% *}" == "$expected_hash" ]] || fail 'runtime archive SHA-256 mismatch'
    tar -xzf "$archive" -C "$stage" || fail 'runtime archive extraction failed'
    runtime_cli="$(find "$stage" -type f -name llama-mtmd-cli -print -quit)"
    [[ -n "$runtime_cli" && -x "$runtime_cli" ]] || fail 'verified release has no executable llama-mtmd-cli'
}

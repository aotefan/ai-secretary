#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
[[ -f Tools/MediaBenchmark/evaluate.swift ]] || { echo 'FAIL: aggregate evaluator missing' >&2; exit 1; }
swift build --product MediaBenchmark >/dev/null
BIN="$(swift build --show-bin-path)/MediaBenchmark"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
/usr/bin/python3 - "$BIN" "$TMP" <<'PY'
import json, pathlib, subprocess, sys, uuid
binary, root = sys.argv[1], pathlib.Path(sys.argv[2])
labels = 'text_message image video file link_card mini_program sticker voice system_message merged_chat_record quoted_message unknown'.split()
def row(truth, prediction, **extra):
    return dict(sample_id=str(uuid.uuid4()), truth=truth, prediction=prediction, **extra)
def run(rows, good=True):
    path = root / 'PRIVATE_FIXTURE_PATH.jsonl'
    path.write_text(''.join(json.dumps(x) + '\n' for x in rows))
    result = subprocess.run([binary, 'evaluate', str(path)], capture_output=True, text=True)
    assert (result.returncode == 0) == good, result
    assert 'PRIVATE_FIXTURE' not in result.stdout + result.stderr
    for x in rows:
        assert x['sample_id'] not in result.stdout + result.stderr
    return result.stdout
rows = [row(x, x) for x in labels] + [row('image', 'text_message'), row('link_card', 'unknown')]
report = run(rows)
assert report == run(rows), 'report must be deterministic'
assert 'sample_count: 14' in report
assert 'unknown_rate: 14.29%' in report
assert 'non_text_as_text_count: 1' in report
assert '| kind | support | precision | recall |' in report
assert '| image | 2 | 100.00% | 50.00% |' in report
assert '| text_message | 1 | 50.00% | 100.00% |' in report
assert '| truth / prediction | ' + ' | '.join(labels) + ' |' in report
matrix = report.split('| truth / prediction |')[1].strip().splitlines()[2:]
assert len(matrix) == 12
for label, line in zip(labels, matrix):
    cells = [x.strip() for x in line.split('|')[1:-1]]
    assert cells[0] == label and len(cells[1:]) == 12
    assert all(x.isdigit() for x in cells[1:])
missing = run([row('image', 'image')])
assert '证据不足' in missing and '| video | 0 | 证据不足 | 证据不足 |' in missing
empty = run([])
assert '证据不足' in empty and '100.00%' not in empty
for bad in ['text', 'link', 'unknownMedia', 'INVALID_PRIVATE_FIXTURE']:
    run([row('image', bad)], False)
    run([row(bad, 'image')], False)
duplicate = row('image', 'image')
run([duplicate, duplicate], False)
run([dict(duplicate, sample_id=duplicate['sample_id'].lower()), duplicate], False)
run([dict(duplicate, sample_id='PRIVATE_FIXTURE_UUID')], False)
run([row('image', 'image', text='PRIVATE_FIXTURE_TEXT')], False)
print('PASS: deterministic aggregate metrics, 12x12 matrix, insufficient evidence, strict rows')
PY

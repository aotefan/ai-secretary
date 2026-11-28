#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
[[ -f Tools/MediaBenchmark/main.swift ]] || { echo 'FAIL: FIFO benchmark runner missing' >&2; exit 1; }
swift build --product MediaBenchmark >/dev/null
BIN="$(swift build --show-bin-path)/MediaBenchmark"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
/usr/bin/python3 - "$BIN" "$TMP" <<'PY'
import os, pathlib, signal, subprocess, sys, time
binary, root = sys.argv[1], pathlib.Path(sys.argv[2])
script, trace, child = root / 'classifier.sh', root / 'trace', root / 'child'
base = '''#!/bin/bash
set -euo pipefail
[[ "$1" == --image && -p "$2" ]]
[[ "$(stat -f%Lp "$2")" == 600 ]]
[[ "$(stat -f%Lp "$(dirname "$2")")" == 700 ]]
[[ "$(ls -A "$(dirname "$2")" | wc -l | tr -d ' ')" == 1 ]]
printf '%s' "$2" > "$TRACE"
'''
env = dict(os.environ, TRACE=str(trace), CHILD=str(child))
def run(tail, success=False, interrupt=False, timeout='2', fixture=None):
    script.write_text(base + tail)
    if trace.exists(): trace.unlink()
    args = [binary, 'fifo-smoke', str(script), timeout] + ([str(fixture)] if fixture else [])
    process = subprocess.Popen(args, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if interrupt:
        deadline = time.monotonic() + 4
        while not trace.exists() and time.monotonic() < deadline: time.sleep(.02)
        process.send_signal(signal.SIGTERM)
    out, err = process.communicate(timeout=8)
    assert (process.returncode == 0) == success, (out, err, process.returncode)
    assert trace.exists(), (out, err)
    fifo = pathlib.Path(trace.read_text())
    assert not fifo.exists() and not fifo.parent.exists(), 'FIFO directory leaked'
    assert str(fifo) not in out + err and 'PRIVATE_DIAGNOSTIC' not in out + err
    return out
valid = '''cat "$2" >/dev/null
printf '%s' '{"kind":"image","explanation":"PRIVATE_DIAGNOSTIC","source":"offlineVLM"}'
'''
assert 'prediction: image' in run(valid, True)
assert 'prediction: unknown' in run('cat "$2" >/dev/null\nprintf malformed', True)
for output in [
    '{"kind":"text","explanation":"diagnostic","source":"offlineVLM"}',
    '{"kind":"image","explanation":"diagnostic","source":"coreML"}',
    '{"kind":"image","explanation":"diagnostic","source":"offlineVLM","confidence":"1"}',
    '{"kind":"image","explanation":"","source":"offlineVLM"}',
]:
    assert 'prediction: unknown' in run('cat "$2" >/dev/null\nprintf \'%s\' \'' + output + "'", True)
run('exit 17\n')
run('cat "$2" >/dev/null\nexit 17\n')
run('sleep 30\n')
run('sleep 30\n', interrupt=True, timeout='30')
run('sleep 30 &\nprintf "%s" "$!" > "$CHILD"\nwait\n')
child_pid = int(child.read_text())
for _ in range(50):
    try: os.kill(child_pid, 0)
    except ProcessLookupError: break
    time.sleep(.02)
else: raise AssertionError('classifier descendant survived timeout')
run('head -c 1 "$2" >/dev/null\nexit 17\n')
run('cat "$2" >/dev/null\nprintf "PRIVATE_DIAGNOSTIC" >&2\nexit 17\n')
assert 'prediction: unknown' in run('cat "$2" >/dev/null\n/usr/bin/head -c 200000 /dev/zero', True)
large = root / 'synthetic-large.bin'
large.write_bytes(b'SYNTHETIC' * 131072)
assert 'prediction: image' in run(valid, True, fixture=large)
run('head -c 1 "$2" >/dev/null\nexit 0\n', fixture=large)
print('PASS: FIFO permissions, no plaintext image, EOF, failure, timeout, signal cleanup')
PY

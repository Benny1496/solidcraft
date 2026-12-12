import hashlib
import json
import pathlib
import re
import subprocess
import sys

mode, out_arg, pin = sys.argv[1:]
out = pathlib.Path(out_arg)
m = json.loads((out / 'inputs.json').read_text())
assert m['base'] == pin

def digest(path):
    return hashlib.sha256(pathlib.Path(path).read_bytes()).hexdigest()

def blob(path):
    return subprocess.check_output(['git', 'hash-object', path], text=True).strip()

if mode == 'base':
    assert len(m['files']) == len({f['path'] for f in m['files']}) == 5
    assert len(m['pins']) == 18 and len(m['reference_files']) == 3
    old = (out / 'original.patch').read_text().splitlines()
    new = (out / 'candidate.patch').read_text().splitlines()
    def edits(lines):
        return [s for s in lines if s.startswith(('+', '-')) and not s.startswith(('+++ ', '--- '))]
    assert edits(old) == edits(new)
    assert sum(s.startswith('@@ ') for s in new) == sum(f['hunks'] for f in m['files']) == 9
    assert sum(s.startswith('+') for s in edits(new)) == 726
    assert sum(s.startswith('-') for s in edits(new)) == 65
    for p, h in m['pins'].items():
        assert blob(p) == h, p
    for f in m['files']:
        assert blob(f['path']) == f['base_blob'] and digest(f['path']) == f['base_sha256'], f['path']
    for f in m['reference_files']:
        assert blob(f['path']) == f['blob'] and digest(f['path']) == f['sha256'], f['path']
    (out / 'expected-paths.txt').write_text(''.join(f'{p}\n' for p in sorted(f['path'] for f in m['files'])))
    print('PASS: identical T354 patch edit lines, nine hunks, five base file pins, three reference pins, 18 config pins')
elif mode == 'candidate':
    hashes = {f['path']: f['sha256'] for f in m['files'] + m['reference_files']}
    for p, h in m['pins'].items():
        assert blob(p) == h, p
        hashes[p] = digest(p)
    for p, h in hashes.items():
        assert digest(p) == h, p
    (out / 'source-sha256.txt').write_text(''.join(f'{h}  {p}\n' for p, h in sorted(hashes.items())))
    names = {r['name']: [r['path']] for r in m['inventory']}
    assert len(names) == len(m['inventory']) == 22
    assert len(m['helpers']) == 3 and not (set(names) & set(m['helpers']))
    expected = names | m['helpers']
    found = {n: [] for n in expected}
    pattern = re.compile(r'\bfn\s+(' + '|'.join(map(re.escape, expected)) + r')\s*\(')
    tracked = subprocess.check_output(['git', 'ls-files', '-z', '--', '*.rs']).decode().split('\0')
    for path in filter(None, tracked):
        for match in pattern.finditer(pathlib.Path(path).read_text(encoding='utf-8')):
            found[match.group(1)].append(path)
    (out / 'test-inventory.json').write_text(json.dumps({n: found[n] for n in names}, indent=2) + '\n')
    (out / 'helper-inventory.json').write_text(json.dumps({n: found[n] for n in m['helpers']}, indent=2) + '\n')
    assert found == expected, found
    print('PASS: 26 source hashes, 22 test definitions and three helper definitions across tracked Rust files')
elif mode == 'scope':
    def parse(name):
        rows = [line.split('=', 1) for line in (out / (name + '.stdout.log')).read_text().splitlines()]
        result = dict(rows)
        assert len(rows) == len(result) == 2 and set(result) == {'full', 'packages'}
        return result
    a, o = parse('affected'), parse('owners')
    selected, owners = a['packages'].split(), o['packages'].split()
    meta = json.loads((out / 'cargo-metadata.json').read_text())
    pkgs = {p['name']: p for p in meta['packages']}
    assert set(selected) <= set(pkgs)
    summary = {'owners': owners, 'affected': selected, 'full': a['full'], 'declared_targets': {p: pkgs[p]['targets'] for p in selected}, 'prediction': m['predicted_affected']}
    (out / 'scope-plan.json').write_text(json.dumps(summary, indent=2) + '\n')
    assert a['full'] == o['full'] == 'false', (a, o)
    assert owners == m['expected_owners'], o
    assert len(selected) == len(set(selected)) and set(owners) <= set(selected), a
    print('PASS: official affected.py confirms', len(owners), 'owners and', len(selected), 'affected packages;', sum(len(pkgs[p]['targets']) for p in selected), 'declared targets')
else:
    raise SystemExit(2)

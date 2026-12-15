import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys
import time

OUT = pathlib.Path(os.environ['RUNNER_TEMP']) / 'pr16310-m1'
SRC = pathlib.Path(os.environ['RUNNER_TEMP']) / 'pr16310-source'
INPUT = OUT / 'input'
HEAD = 'fe58b00c7247201a77b23272ffff9777ecf7627d'
MAIN = '76441fa1f66087b3757a432401cbba0636aa45bd'
BASE = '1f399ea5a863df6ef9842f0137fc7f693d619a3b'
TREE = 'bb7a2f70b68d31fa80494e75ffe577dc01a4827d'
M = json.loads((INPUT / 'manifest.json').read_text())
assert (M['head'], M['main'], M['mergebase'], M['candidate_tree']) == (HEAD, MAIN, BASE, TREE)
assert M['parents'] == [HEAD, MAIN]
FILES = {f['path']: f for f in M['files']}
assert len(FILES) == len(M['files']) == 12
assert len(M['tests']) == len({t['name'] for t in M['tests']}) == 30


def run(name, args, allowed=(0,), limit=60, data=None):
    start = time.monotonic()
    p = subprocess.run(['timeout', '--signal=TERM', '--kill-after=20s', str(limit), *args],
                       cwd=SRC, input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    (OUT / (name + '.stdout.log')).write_bytes(p.stdout)
    (OUT / (name + '.stderr.log')).write_bytes(p.stderr)
    (OUT / (name + '.exit.json')).write_text(json.dumps({'argv': args, 'exit': p.returncode,
        'seconds': round(time.monotonic() - start, 3)}, indent=2) + '\n')
    print(name, 'exit', p.returncode, flush=True)
    if p.returncode not in allowed:
        print(p.stderr.decode(errors='replace')[-6000:], flush=True)
        raise SystemExit(1)
    return p


def git(name, *args, **kw):
    return run(name, ['git', *args], **kw).stdout


def tree(name, rev):
    data = git(name, 'ls-tree', '-r', '-z', rev)
    result = {}
    for row in data.split(b'\0'):
        if row:
            info, path = row.split(b'\t', 1)
            result[path.decode()] = info.decode().split()
    return result


def resources(name):
    run(name + '-memory', ['free', '-m'])
    run(name + '-disk', ['df', '-h', str(SRC)])


def preflight():
    SRC.mkdir()
    resources('initial')
    git('init', 'init', '-q')
    git('remote', 'remote', 'add', 'origin', 'https://github.com/tangency-labs/solidcraft.git')
    git('partial', 'config', 'remote.origin.promisor', 'true')
    git('filter', 'config', 'remote.origin.partialclonefilter', 'blob:none')
    git('hooks', 'config', 'core.hooksPath', '/dev/null')
    git('fetch', 'fetch', '--no-tags', '--filter=blob:none',
        'origin', HEAD, MAIN, limit=480)
    assert git('shallow-state', 'rev-parse', '--is-shallow-repository').decode().strip() == 'false'
    assert git('merge-base', 'merge-base', HEAD, MAIN).decode().strip() == BASE
    for label, rev, expected in [('head', HEAD, '54409be23b936eb97d37e87417a777959f4138ff'),
                                 ('main', MAIN, M['main_tree']), ('base', BASE, 'ff9a3d8d121192bdc40bd6f9de52488a2740d742')]:
        assert git(label + '-tree', 'rev-parse', rev + '^{tree}').decode().strip() == expected
    git('checkout', 'switch', '--detach', HEAD, limit=300)
    git('origin-main', 'update-ref', 'refs/remotes/origin/main', MAIN)
    p = run('merge', ['git', '-c', 'user.name=SolidCraft isolated test', '-c', 'user.email=test@invalid.example',
                     'merge', '--no-ff', '--no-commit', MAIN], allowed=(0, 1), limit=240)
    conflicts = git('conflicts', 'diff', '--name-only', '--diff-filter=U', '-z').decode().split('\0')
    conflicts = set(filter(None, conflicts))
    allowed = {'crates/ui-egui/src/lib.rs', 'crates/ui-egui/src/drawing_workspace.rs'}
    assert conflicts <= allowed and bool(conflicts) == (p.returncode == 1), conflicts
    assert git('merge-head', 'rev-parse', 'MERGE_HEAD').decode().strip() == MAIN
    git('unmerged-index', 'ls-files', '-u')
    for path in sorted(conflicts):
        f = FILES[path]
        draft = INPUT / f['ha_file']
        assert git('draft-' + pathlib.Path(path).name, 'hash-object', str(draft)).decode().strip() == f['candidate_blob']
        (SRC / path).write_bytes(draft.read_bytes())
        git('resolve-' + pathlib.Path(path).name, 'add', '--', path)
    assert not git('remaining-conflicts', 'ls-files', '-u')
    actual = git('merged-tree', 'write-tree').decode().strip()
    assert actual == TREE, (actual, TREE)
    before, after = tree('main-files', MAIN), tree('candidate-files', TREE)
    changed = {p for p in before.keys() | after.keys() if before.get(p) != after.get(p)}
    assert changed == set(FILES), changed ^ set(FILES)
    assert len(before) == 19493 and len(after) == 19501
    for path, f in FILES.items():
        assert (before.get(path) or [None, None, None])[2] == f['main_blob']
        assert after[path] == [f['mode'], 'blob', f['candidate_blob']]
    git('diff-check', 'diff', '--cached', '--check', MAIN)
    git('net-diff', 'diff', '--cached', '--binary', MAIN)
    stats = git('numstat', 'diff', '--cached', '--numstat', MAIN).decode().splitlines()
    counts = [s.split('\t', 2) for s in stats]
    assert len(counts) == 12 and sum(int(s[0]) for s in counts) == 2001 and sum(int(s[1]) for s in counts) == 4
    git('commit', '-c', 'user.name=SolidCraft isolated test', '-c', 'user.email=test@invalid.example',
        '-c', 'commit.gpgsign=false', 'commit', '-m', M['message'])
    parents = git('parents', 'rev-list', '--parents', '-n', '1', 'HEAD').decode().split()
    assert parents[1:] == [HEAD, MAIN]
    assert git('commit-tree', 'rev-parse', 'HEAD^{tree}').decode().strip() == TREE
    assert not git('status-pre', 'status', '--porcelain', '--untracked-files=all')
    paths = git('changed-paths', 'diff', '--name-only', '-z', MAIN, 'HEAD')
    (OUT / 'paths.nul').write_bytes(paths)
    expected = {t['name']: t['path'] for t in M['tests']}
    expected['workspace_redo_keeps_model_and_drawing_histories_separate'] = 'crates/ui-egui/src/drawing_workspace.rs'
    pattern = re.compile(rb'\bfn\s+(' + b'|'.join(n.encode() for n in expected) + rb')\s*\(')
    found = {n: [] for n in expected}
    for path in git('rust-paths', 'ls-files', '-z', '--', '*.rs').decode().split('\0'):
        if path:
            for match in pattern.finditer((SRC / path).read_bytes()):
                found[match.group(1).decode()].append(path)
    (OUT / 'inventory.json').write_text(json.dumps(found, indent=2) + '\n')
    assert found == {n: [p] for n, p in expected.items()}, found
    (OUT / 'preflight.json').write_text(json.dumps({'commit': parents[0], 'parents': parents[1:],
        'tree': actual, 'conflicts': sorted(conflicts), 'changed_paths': sorted(changed),
        'unchanged_main_paths': 19489, 'new_test_definitions': 30}, indent=2) + '\n')
    resources('preflight')


def checks():
    assert (OUT / 'preflight.json').is_file()
    assert git('check-tree', 'rev-parse', 'HEAD^{tree}').decode().strip() == TREE
    assert run('rustc', ['rustc', '--version']).stdout.decode().split()[1] == '1.99.1'
    run('cargo-version', ['cargo', '--version'])
    run('rustfmt-version', ['rustfmt', '--version'])
    fmt = run('format', ['cargo', 'fmt', '--all', '--', '--check'], allowed=tuple(range(256)), limit=300)
    meta = run('metadata', ['cargo', 'metadata', '--locked', '--no-deps', '--format-version', '1'], allowed=tuple(range(256)), limit=240)
    scope = None
    if meta.returncode == 0:
        metadata = OUT / 'metadata.stdout.log'
        packages = json.loads(meta.stdout)['packages']
        args = ['python3', '-I', 'scripts/ci/affected.py', '--paths', str(OUT / 'paths.nul'), '--metadata', str(metadata)]
        actual = run('affected', args).stdout.decode()
        owners = run('owners', args + ['--owners']).stdout.decode()
        assert 'full=true' in actual.splitlines(), actual
        assert 'full=true' in owners.splitlines(), owners
        scope = {'affected': actual, 'owners': owners, 'workspace_packages': sorted(p['name'] for p in packages),
                 'declared_targets': {p['name']: len(p['targets']) for p in packages}}
        (OUT / 'scope.json').write_text(json.dumps(scope, indent=2) + '\n')
    assert not git('final-status', 'status', '--porcelain', '--untracked-files=all')
    assert git('final-tree', 'rev-parse', 'HEAD^{tree}').decode().strip() == TREE
    resources('final')
    assert fmt.returncode == meta.returncode == 0 and scope is not None, (fmt.returncode, meta.returncode)
    (OUT / 'result.txt').write_text('PASS: M1 actual pinned merge, full tree, 12 paths, 31 definitions, format and scope; no builds or functional tests\n')


if sys.argv[1:] == ['preflight']:
    preflight()
elif sys.argv[1:] == ['checks']:
    checks()
else:
    raise SystemExit(2)

"""Release checks shared by the GitHub Actions jobs (Python 3.11+)."""

import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import tomllib
from urllib.error import HTTPError
from urllib.request import urlopen

MODULE = 'f4ah6o/wasm2moon'
ASSETS = {f'wasm2moon-{target}' for target in (
    'linux-x86_64', 'linux-aarch64', 'darwin-aarch64', 'windows-x86_64.exe',
)}


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def version(text):
    manifest = tomllib.loads(text)
    value = manifest['version']
    if manifest['name'] != MODULE or not re.fullmatch(r'(?:0|[1-9]\d*)(?:\.(?:0|[1-9]\d*)){2}', value):
        raise ValueError('Expected f4ah6o/wasm2moon and a stable X.Y.Z version')
    return value


def check_latest():
    if os.environ['GITHUB_EVENT_NAME'] != 'push' or os.environ['GITHUB_REF'] != 'refs/tags/latest':
        raise ValueError('Only a latest tag push can publish')
    sha = run('git', 'rev-parse', 'HEAD')
    if not check_tag('latest', sha):
        raise ValueError('The latest tag was deleted')
    return sha


def prepare(current):
    if os.environ['GITHUB_EVENT_NAME'] == 'pull_request':
        return ''
    sha = check_latest()
    run('git', 'merge-base', '--is-ancestor', 'HEAD', 'origin/main')
    tag = 'v' + current
    check_tag(tag, sha)
    for other in run('git', 'tag', '--list', 'v*').splitlines():
        if re.fullmatch(r'v[0-9]+\.[0-9]+\.[0-9]+', other):
            if tuple(map(int, other[1:].split('.'))) > tuple(map(int, current.split('.'))):
                raise ValueError(f'Version downgrade from {other} to {tag}')
    return tag


def registry(current):
    try:
        with urlopen('https://mooncakes.io/api/v0/modules/' + MODULE, timeout=30) as response:
            data = json.load(response)
    except HTTPError as error:
        if error.code == 404 and json.load(error).get('detail') == 'Module not found':
            return 'missing'
        raise
    if data['module'] != MODULE or not isinstance(data['versions'], list):
        raise ValueError('Unexpected Mooncakes response')
    for item in data['versions']:
        if item['version'] == current:
            if item['yanked'] is not False:
                raise ValueError('Version has been yanked')
            return 'present'
    return 'missing'


def verify_assets(release, directory):
    assets = release['assets']
    if release['draft'] or release['prerelease'] or len(assets) != len(ASSETS) or {a['name'] for a in assets} != ASSETS:
        raise ValueError('Expected a complete stable release with four binaries')
    for asset in assets:
        path = directory / asset['name']
        with path.open('rb') as binary:
            digest = hashlib.file_digest(binary, 'sha256').hexdigest()
        if not path.stat().st_size or asset['digest'] != 'sha256:' + digest:
            raise ValueError(f'Invalid GitHub digest for {path}')


def check_tag(tag, sha):
    ref = 'refs/tags/' + tag
    lines = run('git', 'ls-remote', 'origin', ref, ref + '^{}').splitlines()
    refs = {name: commit for commit, name in (line.split() for line in lines)}
    if not refs:
        return False
    if refs.get(ref + '^{}', refs[ref]) != sha:
        raise ValueError(f'Remote {tag} points to another commit; never overwrite a published version')
    return True


def github(tag):
    # Recheck after builds in case latest moved while this run was queued.
    sha = check_latest()
    present = check_tag(tag, sha)
    pages = json.loads(run('gh', 'api', '--paginate', '--slurp', f'repos/{MODULE}/releases?per_page=100'))
    existing = [r for page in pages for r in page if r['tag_name'] == tag]
    endpoint = f'repos/{MODULE}/releases/tags/{tag}'
    if existing:
        if not present or len(existing) != 1:
            raise ValueError('Ambiguous release or missing tag')
        # Rebuilds can differ; verify the original upload on retries.
        with tempfile.TemporaryDirectory() as temp:
            run('gh', 'release', 'download', tag, '--dir', temp)
            verify_assets(existing[0], Path(temp))
        return
    directory = Path('release')
    if {p.name for p in directory.iterdir()} != ASSETS:
        raise ValueError('Missing or extra build artifacts')
    if not present:
        # Create only: a concurrent attempt to claim this version must fail.
        run('gh', 'api', '--method', 'POST', f'repos/{MODULE}/git/refs',
            '-f', f'ref=refs/tags/{tag}', '-f', f'sha={sha}')
    run('gh', 'release', 'create', tag, '--verify-tag', '--generate-notes', '--title', tag,
        *(str(directory / name) for name in sorted(ASSETS)))
    if not check_tag(tag, sha):
        raise ValueError('Missing release tag')
    verify_assets(json.loads(run('gh', 'api', endpoint)), directory)


if __name__ == '__main__':
    current = version(Path('moon.mod').read_text())
    if sys.argv[1:] == ['prepare']:
        print(prepare(current))
    elif sys.argv[1:] == ['registry']:
        print(registry(current))
    elif sys.argv[1:] == ['github']:
        github('v' + current)
    else:
        sys.exit('Usage: release.py prepare|registry|github')

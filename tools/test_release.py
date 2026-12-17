import hashlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from urllib.error import HTTPError

import release


class ReleaseTests(unittest.TestCase):
    def test_only_latest_push(self):
        for ref in ('refs/heads/main', 'refs/heads/latest', 'refs/tags/v0.1.0'):
            with patch.dict('os.environ', GITHUB_EVENT_NAME='push', GITHUB_REF=ref):
                with self.assertRaises(ValueError):
                    release.prepare('0.1.0')
        with patch.dict('os.environ', GITHUB_EVENT_NAME='pull_request'):
            self.assertEqual(release.prepare('0.1.0'), '')

    @patch.dict('os.environ', GITHUB_EVENT_NAME='push', GITHUB_REF='refs/tags/latest')
    @patch('release.run')
    def test_latest(self, run):
        for existing in ('', 'sha\trefs/tags/v0.10.0'):
            run.side_effect = ['sha', 'sha\trefs/tags/latest', '', existing, 'v0.9.0']
            self.assertEqual(release.prepare('0.10.0'), 'v0.10.0')
        for responses in (['sha', ''], ['sha', 'other\trefs/tags/latest'],
                          ['sha', 'sha\trefs/tags/latest', '', 'other\trefs/tags/v0.1.0'],
                          ['sha', 'sha\trefs/tags/latest', '', '', 'v0.2.0']):
            run.side_effect = responses
            with self.assertRaises(ValueError):
                release.prepare('0.1.0')

    @patch('release.run')
    def test_remote_tag(self, run):
        run.return_value = ''
        self.assertFalse(release.check_tag('v1', 'sha'))
        run.return_value = 'obj\trefs/tags/v1\nsha\trefs/tags/v1^{}'
        self.assertTrue(release.check_tag('v1', 'sha'))
        with self.assertRaises(ValueError):
            release.check_tag('v1', 'other')

    @patch('release.urlopen')
    def test_first_publication(self, fetch):
        for code, detail in [(404, 'Module not found'), (404, 'Not Found'), (503, 'Unavailable')]:
            body = io.BytesIO(json.dumps({'detail': detail}).encode())
            fetch.side_effect = HTTPError('url', code, detail, {}, body)
            if detail == 'Module not found':
                self.assertEqual(release.registry('0.1.0'), 'missing')
            else:
                with self.assertRaises(HTTPError):
                    release.registry('0.1.0')

    @patch('release.urlopen')
    def test_already_published(self, fetch):
        item = {'version': '0.1.0', 'yanked': False}
        for yanked in (False, True):
            item['yanked'] = yanked
            data = {'module': release.MODULE, 'versions': [item]}
            fetch.return_value = io.BytesIO(json.dumps(data).encode())
            if yanked:
                with self.assertRaises(ValueError):
                    release.registry('0.1.0')
            else:
                self.assertEqual(release.registry('0.1.0'), 'present')

    def test_release_assets(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            assets = []
            data = {'draft': False, 'prerelease': False, 'assets': assets}
            for name in release.ASSETS:
                content = name.encode()
                (directory / name).write_bytes(content)
                assets.append({'name': name, 'digest': 'sha256:' + hashlib.sha256(content).hexdigest()})
            release.verify_assets(data, directory)
            assets[-1]['digest'] = None
            with self.assertRaises(ValueError):
                release.verify_assets(data, directory)
            assets.pop()
            with self.assertRaises(ValueError):
                release.verify_assets(data, directory)

    def test_binstall_asset_names(self):
        manifest = json.loads(Path('moon-binstall.json').read_text())
        entry, = manifest['packages']
        self.assertEqual(entry['package'], 'cmd/main')
        self.assertEqual(entry['pkg-fmt'], 'bin')
        repo = 'https://github.com/' + release.MODULE
        for target in ('linux-x86_64', 'linux-aarch64', 'darwin-aarch64'):
            url = entry['pkg-url'].format(repo=repo, bin=entry['binary'], target=target, version='0.1.0')
            self.assertEqual(url, f'{repo}/releases/download/v0.1.0/wasm2moon-{target}')
            self.assertIn(url.split('/')[-1], release.ASSETS)

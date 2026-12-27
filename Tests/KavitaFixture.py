"""Run against a fresh copy of the official Kavita 0.9.2 macOS arm64 archive."""
import hashlib
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import sys
import tarfile
import tempfile
import time
from urllib.request import build_opener, ProxyHandler, Request

from KomgaFixture import make_books


SHA256 = '04044c3c4b3d10011ffe8943aed9cdfdb299c07ed53dda9b1e198fe55631e6a4'


def exercise(root, server, address, binary):
    opener = build_opener(ProxyHandler({}))
    headers = {'Content-Type': 'application/json'}

    def api(path, payload=None):
        data = json.dumps(payload).encode() if payload is not None else None
        req = Request(address + '/api/' + path, data=data, headers=headers)
        with opener.open(req, timeout=20) as response:
            return json.loads(response.read() or b'null')

    for _ in range(220):
        if server.poll() is not None:
            raise RuntimeError('Kavita exited before the test')
        if 'Now listening on: ' + address.split('/fixture')[0] in (root / 'server.log').read_text(errors='replace'):
            break
        time.sleep(0.5)
    else:
        raise RuntimeError('Kavita did not start on the loopback address')

    account = {'username': 'fixture', 'password': secrets.token_urlsafe(24) + 'aB#4'}
    api('Account/register', {**account, 'email': 'fixture@example.invalid'})
    headers['Authorization'] = 'Bearer ' + api('Account/login', account)['token']
    key = api('Account/create-auth-key', {'name': 'test', 'keyLength': 32})['key']
    del headers['Authorization']
    headers['X-API-Key'] = key
    books = root / 'books' / 'Orchard'
    make_books(books)
    for book in books.glob('*.cbz'):
        book.rename(books / f'Orchard v0{book.stem[-1]}.cbz')
    api('Library/create', {
        'id': 0, 'name': 'Kavita Fixture', 'type': 0, 'folders': [str(books.parent)],
        'metadataProvider': 3, 'fileGroupTypes': [1], 'excludePatterns': [],
        'includeInDashboard': True, 'includeInSearch': True,
        'allowMetadataMatching': False, 'allowScrobbling': False, 'enableMetadata': False,
        'inheritWebLinksFromFirstChapter': False, 'manageCollections': False,
        'manageReadingLists': False, 'removePrefixForSortName': False,
    })
    for _ in range(80):
        series = api('Series/v2?PageNumber=1&PageSize=36', {'statements': [], 'combination': 1})
        if len(series) == 1 and series[0]['pages'] == 8 and series[0]['hasCoverImage']:
            break
        time.sleep(0.5)
    else:
        raise RuntimeError('Kavita did not index the sample books')
    (root / 'key').write_text(key)
    (root / 'address').write_text(address)
    subprocess.run([binary], check=True, env={**os.environ, 'SHIORI_KAVITA_FIXTURE': str(root)})
    volumes = api('Series/volumes?seriesId=' + str(series[0]['id']))
    if sorted(v['pagesRead'] for v in volumes) != [0, 4]:
        raise RuntimeError('Unexpected chapter progress on server')


if __name__ == '__main__':
    archive = Path(sys.argv[1]).resolve(strict=True)
    with archive.open('rb') as stream:
        if hashlib.file_digest(stream, 'sha256').hexdigest() != SHA256:
            raise ValueError('Use the official v0.9.2 kavita-osx-arm64.tar.gz')
        stream.seek(0)
        with tempfile.TemporaryDirectory() as work:
            root = Path(work).resolve()
            with tarfile.open(fileobj=stream) as bundle:
                bundle.extractall(root, filter='data')
            app = root / 'Kavita'
            with socket.socket() as sock:
                sock.bind(('127.0.0.1', 0))
                port = sock.getsockname()[1]
            config = json.loads((app / 'appsettings-init.json').read_text())
            config.update(Port=port, IpAddresses='127.0.0.1', BaseUrl='/fixture/', TokenKey=secrets.token_urlsafe(90))
            (app / 'config').mkdir(exist_ok=True)
            (app / 'config/appsettings.json').write_text(json.dumps(config))
            with (root / 'server.log').open('w') as log:
                server = subprocess.Popen([str(app / 'Kavita')], cwd=app, stdout=log, stderr=subprocess.STDOUT,
                                          env={**os.environ, 'HOME': str(root)})
                try:
                    exercise(root, server, f'http://127.0.0.1:{port}/fixture', sys.argv[2])
                finally:
                    server.terminate()
                    try:
                        server.wait(timeout=15)
                    except subprocess.TimeoutExpired:
                        server.kill()
                        server.wait()

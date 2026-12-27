"""Run the compiled checks against a disposable, loopback-only Komga instance."""
import base64
import json
import os
from pathlib import Path
import re
import secrets
import struct
import subprocess
import sys
import tempfile
import time
from urllib.request import build_opener, ProxyHandler, Request
from zipfile import ZipFile
import zlib


def chunk(kind, data):
    return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))


def make_books(folder):
    folder.mkdir(parents=True)
    for volume in (1, 2):
        with ZipFile(folder / f'Volume {volume}.cbz', 'w') as archive:
            for page in range(1, 5):
                row = b'\0' + bytes((page * 50, 100, volume * 70)) * 600
                png = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>2I5B', 600, 900, 8, 2, 0, 0, 0))
                archive.writestr(f'{page}.png', png + chunk(b'IDAT', zlib.compress(row * 900)) + chunk(b'IEND', b''))


def exercise(root, server, binary):
    deadline = time.monotonic() + 100
    while time.monotonic() < deadline and server.poll() is None:
        started = re.search(r'Tomcat started on port (\d+) ', (root / 'server.log').read_text())
        if started:
            break
        time.sleep(0.5)
    else:
        raise RuntimeError('The disposable Komga instance did not start; check the JAR and Java version')
    address = 'http://127.0.0.1:' + started.group(1) + '/fixture'
    opener = build_opener(ProxyHandler({}))
    email = 'fixture@example.invalid'
    password = secrets.token_urlsafe(24)
    auth = {'Authorization': 'Basic ' + base64.b64encode(f'{email}:{password}'.encode()).decode()}

    def api(path, payload=None, headers=auth):
        data = json.dumps(payload).encode() if payload is not None else None
        request = Request(address + '/api/' + path, data=data, headers={'Content-Type': 'application/json', **headers})
        with opener.open(request, timeout=15) as response:
            return json.loads(response.read() or b'null')

    api('v1/claim', {}, {'X-Komga-Email': email, 'X-Komga-Password': password})
    key = api('v2/users/me/api-keys', {'comment': 'temporary fixture'})['key']
    api('v1/libraries', {'name': 'Shiori Fixture', 'root': str(root / 'books')})
    for _ in range(80):
        books = api('v1/books/list', {})['content']
        if len(books) == 2 and all(b['media']['status'] == 'READY' for b in books):
            break
        time.sleep(0.5)
    else:
        raise RuntimeError('Komga did not index both sample books')
    for name, value in [('pw', password), ('apikey', key), ('address', address)]:
        (root / name).write_text(value)
    subprocess.run([binary], check=True, env={**os.environ, 'SHIORI_KOMGA_FIXTURE': str(root)})


if __name__ == '__main__':
    jar = Path(sys.argv[1]).resolve(strict=True)
    with tempfile.TemporaryDirectory() as work:
        root = Path(work).resolve()
        make_books(root / 'books' / 'Orchard')
        with (root / 'server.log').open('w') as log:
            server = subprocess.Popen([
                'java', '-Xmx512m', '-Djava.awt.headless=true', f'-Duser.home={root}', '-jar', str(jar),
                f'--komga.config-dir={root}/config', '--server.address=127.0.0.1', '--server.port=0',
                '--server.servlet.context-path=/fixture',
            ], cwd=root, stdout=log, stderr=subprocess.STDOUT)
            try:
                exercise(root, server, sys.argv[2])
            finally:
                server.terminate()
                try:
                    server.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait()

"""Run only the pinned Suwayomi release, on loopback with a disposable library."""
import base64
import hashlib
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import sys
import tempfile
import time
from urllib.request import build_opener, HTTPRedirectHandler, ProxyHandler, Request

from KomgaFixture import make_books


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def exercise(root, server, port, password, binary):
    address = f'http://127.0.0.1:{port}'
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline and server.poll() is None:
        log = (root / 'server.log').read_text(errors='replace')
        if 'Server is available at:' in log and address in log:
            break
        time.sleep(0.5)
    else:
        raise RuntimeError('Disposable Suwayomi failed to start; check the runtime and jar')

    opener = build_opener(ProxyHandler({}), NoRedirect())
    auth = 'Basic ' + base64.b64encode(f'fixture:{password}'.encode()).decode()

    def api(path):
        request = Request(address + '/api/v1/' + path, headers={'Authorization': auth})
        with opener.open(request, timeout=15) as response:
            data = response.read()
            return json.loads(data) if data and 'json' in response.headers.get('Content-Type', '') else None

    manga = api('source/0/popular/1')['mangaList']
    assert len(manga) == 1 and manga[0]['title'] == 'Orchard'
    prefix = 'manga/' + str(manga[0]['id'])
    api(prefix)
    api(prefix + '/library')
    assert len(api(prefix + '/chapters')) == 2
    (root / 'address').write_text(address)
    (root / 'password').write_text(password)
    subprocess.run([binary], env={**os.environ, 'SHIORI_SUWAYOMI_FIXTURE': str(root)}, check=True, timeout=120)
    # Verify raw server fields independently of the Swift client's page conversion.
    first, second = sorted(api(prefix + '/chapters'), key=lambda item: item['index'])
    assert not first['read'] and first['lastPageRead'] == 0 and first['lastReadAt'] == 0
    assert second['read'] and second['lastPageRead'] == 3 and second['lastReadAt'] > 0
    print('PASS: raw Suwayomi state: private chapter untouched, completed chapter at index 3')


def main():
    jar = Path(sys.argv[1]).resolve()
    if hashlib.sha256(jar.read_bytes()).hexdigest() != 'dd05d523cc785b7acf90c9feac0bc84c53d5fb3af5ab2a33653646e2076e5217':
        raise ValueError('Expected the official v2.4.2373 Suwayomi-Server jar')
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        make_books(root / 'local' / 'Orchard')
        with socket.socket() as sock:
            sock.bind(('127.0.0.1', 0))
            port = sock.getsockname()[1]
        password = secrets.token_urlsafe(32)
        settings = dict(ip='127.0.0.1', port=port, authMode='basic_auth', authUsername='fixture',
                        authPassword=password, webUIEnabled=False, initialOpenInBrowserEnabled=False,
                        systemTrayEnabled=False, globalUpdateInterval=0, webUIUpdateCheckInterval=0)
        (root / 'server.conf').write_text(''.join(f'server.{k} = {json.dumps(v)}\n' for k, v in settings.items()))
        command = [os.environ.get('SUWAYOMI_TEST_JAVA', 'java'), '-Djava.awt.headless=true',
                   f'-Duser.home={root}', f'-Djava.io.tmpdir={root}', f'-Dsuwayomi.tachidesk.config.server.rootDir={root}',
                   '-Dsuwayomi.tachidesk.config.server.ip=127.0.0.1', f'-Dsuwayomi.tachidesk.config.server.port={port}',
                   '-jar', str(jar)]
        with (root / 'server.log').open('w') as log:
            server = subprocess.Popen(command, cwd=root, stdout=log, stderr=subprocess.STDOUT,
                                      env={'HOME': directory, 'TMPDIR': directory, 'PATH': os.environ['PATH']})
            try:
                exercise(root, server, port, password, sys.argv[2])
            finally:
                server.terminate()
                try:
                    server.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait()


if __name__ == '__main__':
    main()

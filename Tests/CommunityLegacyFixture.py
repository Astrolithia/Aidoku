"""Build tiny legacy .aix inputs without a compiler, live source, or embedded binaries."""
import base64
import json
import zlib
from pathlib import Path
import struct
import sys
from zipfile import ZipFile


OUT = Path(sys.argv[1])
I, F, D = b'\x7f', b'\x7d', b'\x7c'


def uint(n):
    return bytes([n]) if n < 128 else bytes([128 | (n & 127)]) + uint(n >> 7)


def vec(data):
    return uint(len(data)) + data


def items(entries):
    return uint(len(entries)) + b''.join(entries)


def section(kind, data):
    return uint(kind) + vec(data)


def function(args, result=I):
    return b'\x60' + vec(args) + vec(result)


def constant(*args):
    def signed(n):
        return uint(n) if n < 64 else bytes([128 | (n & 127)]) + signed(n >> 7)
    return b''.join(b'\x41' + signed(n) for n in args)


def local(i):
    return b'\x20' + uint(i)


def call(i):
    return b'\x10' + uint(i)


def png(width, height):
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))
    header = struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0)
    rows = (b'\0' + b'\xff\0\0' * width) * height
    data = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header) + chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b'')
    return base64.b64encode(data).decode()


REMOTE = {
    'remote': 'https://example.invalid/page.png',
    'private': 'https://192.168.1.1/private',
    'loopback': 'https://[::1]/',
    'userinfo': 'https://user:password@example.invalid/page',
    'redirect': 'https://example.invalid/redirect',
}


def build(case):
    types = [function(b''), function(I * 2, b''), function(I * 20), function(I * 2),
             function(I * 4 + F * 2 + D + I * 6), function(I * 7), function(I),
             function(b'', b''), function(I * 3), function(I * 3, b'')]
    links = [('std.create_array', 0), ('std.array_append', 1), ('aidoku.create_manga', 2),
             ('aidoku.create_manga_result', 3), ('aidoku.create_chapter', 4), ('aidoku.create_page', 5),
             ('std.array_get', 3), ('std.object_get', 8), ('std.string_len', 6), ('std.read_string', 9),
             ('std.array_len', 6), ('std.destroy', 6 if case == 'signature' else 10)]
    types.append(function(I, b''))
    if case == 'network':
        links.append(('net.send', 10))
    if case == 'defaults':
        links.append(('defaults.get', 6))
    imports = []
    for name, index in links:
        namespace, symbol = name.split('.')
        imports.append(vec(namespace.encode()) + vec(symbol.encode()) + b'\0' + uint(index))
    names = ['initialize', 'get_manga_list', 'get_chapter_list', 'get_page_list', 'get_manga_details']
    if case == 'noDetails':
        names.pop()
    if case.startswith('listing'):
        names.append('get_manga_listing')
    exports = [vec(n.encode()) + b'\0' + uint(len(links) + i) for i, n in enumerate(names)]
    strings = bytearray()

    def text(s):
        pos = len(strings)
        strings.extend(s.encode())
        return constant(pos, len(strings) - pos)

    def body(code, locals_count=0):
        variables = b'\x01' + uint(locals_count) + I if locals_count else b'\0'
        return vec(variables + code + b'\x0b')

    def list_body(index, item, before=b'', after=b''):
        # Keep the array descriptor, append a value, destroy the guest's reference.
        code = before + call(0) + b'\x22' + uint(index) + item + b'\x22' + uint(index + 1)
        code += call(1) + local(index + 1) + call(11) + local(index) + after
        return body(code, 2)

    # Empty query returns no hits. Otherwise use the host's Title filter value as the title.
    query = local(0) + call(10) + b'\x45\x04\x40' + call(0) + constant(0) + call(3) + b'\x0f\x0b'
    query += local(0) + constant(0) + call(6) + text('value') + call(7) + b'\x21\x03'
    copy_title = local(3) + constant(512) + local(3) + call(8) + call(9)
    query += copy_title
    key = constant(65535, 4) if case == 'bounds' else text('book')
    cover = text('https://localhost/cover')
    metadata = cover + constant(512) + local(3) + call(8) + constant(*([0] * 6))
    metadata += text('https://example.invalid/book') + constant(0, 0, 0, 0, 0, 1) + call(2)
    first_page = local(1) + constant(1) + b'\x46'
    search = list_body(2, key + metadata, query, first_page + call(3))
    if case == 'descriptor':
        search = body(constant(4000))
    chapter = text('one') + text('Light') + b'\x43' + struct.pack('<f', 2)
    chapter += b'\x43' + struct.pack('<f', float('nan') if case == 'nan' else 1)
    chapter += b'\x44' + bytes(8) + constant(0, 0) + text('https://example.invalid/chapter') + constant(0, 0) + call(4)
    # Each subsequent entry requires a correctly populated host object, not just a constant ID.
    def verify(field, expected_length):
        return local(0) + text(field) + call(7) + call(8) + constant(expected_length) + b'\x47\x04\x40\x00\x0b'
    details = body(local(0))
    check_book = verify('id', 4)
    if case in ('richDetails', 'wrongDetails'):
        # Historical entries lack this author. Only get_manga_details supplies it.
        detail_key = text('else' if case == 'wrongDetails' else 'book')
        fields = detail_key + cover + text('Full title') + text('Author') + constant(*([0] * 4))
        details = body(fields + constant(*([0] * 8)) + call(2))
        check_book += verify('author', 6)
    chapters = list_body(1, chapter, check_book)
    if case in REMOTE:
        page = constant(0) + text(REMOTE[case]) + constant(0, 0, 0, 0) + call(5)
    elif case in ('image', 'badimage', 'wide'):
        encoded = 'not-a-picture' if case == 'badimage' else png(8193 if case == 'wide' else 2, 1)
        page = constant(0, 0, 0) + text(encoded) + constant(0, 0) + call(5)
    else:
        page = constant(0, 0, 0, 0, 0) + text('Hello') + call(5)
    pages = list_body(1, page, verify('id', 3) + verify('mangaId', 4))
    code = [body(b'\x00' if case == 'trap' else b''), search, chapters, pages, details]
    wasm = b'\0asm\1\0\0\0' + section(1, items(types)) + section(2, items(imports))
    signatures = [7, 6 if case == 'export' else 3, 6, 6, 6]
    if case == 'noDetails':
        signatures.pop()
        code.pop()
    if case.startswith('listing'):
        signatures.append(6 if case == 'listingSignature' else 3)
        # Read the listing object, not a search filter. Return a distinct key on page two.
        name = local(0) + text('name') + call(7) + b'\x21\x03' + copy_title
        first = constant(len(strings))
        strings.extend(b'booknext')
        listing_key = first + first + constant(4) + b'\x6a' + first_page + b'\x1b' + constant(4)
        code.append(list_body(2, listing_key + metadata, name, first_page + call(3))
                    if case in ('listing', 'listingNoNames') else body(constant(4000)))
    wasm += section(3, uint(len(signatures)) + bytes(signatures))
    wasm += section(5, b'\1\0' + uint(513 if case == 'oversize' else 1)) + section(7, items(exports))
    wasm += section(10, items(code)) + section(11, b'\1\0' + constant(0) + b'\x0b' + vec(strings))
    info = dict(id='en.old', lang='en', name='Offline legacy', version=2 if case in ('image', 'trap') else 1)
    manifest = {'info': info}
    if case in ('listing', 'listingSignature', 'listingDescriptor', 'text'):
        manifest['listings'] = [{'name': name} for name in ('热门', '', 'New', '热门', '  ', 'a\0b', 'x' * 257)]
    with ZipFile(OUT / f'{case}.aix', 'w') as archive:
        archive.writestr('Payload/source.json', json.dumps(manifest))
        archive.writestr('Payload/main.wasm', wasm)


for variant in ['text', 'image', 'badimage', 'wide', *REMOTE, 'network', 'defaults', 'trap', 'export',
                'bounds', 'descriptor', 'nan', 'signature', 'oversize',
                'listing', 'listingSignature', 'listingDescriptor', 'listingNoNames',
                'richDetails', 'wrongDetails', 'noDetails']:
    build(variant)

#!/usr/bin/env python3
"""Disposable loopback Suwayomi v2.4.2373 HTTP + GraphQL mock server for Shiori Mihon checks."""

import base64
import json
import os
import subprocess
import sys
import threading
import zlib
import struct
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

SOURCE_ID_ZH = "2499283573021220255"
SOURCE_ID_FR = "7711223344556677889"
PKG_NAME = "eu.kanade.tachiyomi.extension.all.shioritest"


def make_1x1_png(r: int, g: int, b: int) -> bytes:
    def chunk(tag: bytes, data: bytes) -> bytes:
        return (
            struct.pack(">I", len(data))
            + tag
            + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        )

    raw = b"\x00" + bytes([r, g, b, 255])
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 6, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw))
        + chunk(b"IEND", b"")
    )


ICON_PNG = make_1x1_png(40, 120, 210)
PAGE_PNGS = [make_1x1_png(80, 160, 240), make_1x1_png(180, 90, 200), make_1x1_png(40, 200, 120)]


class MockState:
    def __init__(self, username: str, password: str):
        self.expected_auth = "Basic " + base64.b64encode(
            f"{username}:{password}".encode("utf-8")
        ).decode("ascii")
        self.use_legacy_repo_graphql = False
        self.repos: list[str] = []
        self.installed = False
        self.has_update = False
        self.version_code = 12
        self.version_name = "1.4.12"
        self.uploaded_apks: list[tuple[str, int]] = []
        self.last_search_payload: dict | None = None
        self.normal_chapter_fetch_calls = 0
        self.opds_metadata_calls = 0
        self.prefs = {
            "mirror": "https://mirror-a.example",
            "hd_images": True,
            "tags": ["fantasy", "sci-fi"],
            "ua": "ShioriMihon/1.0",
        }


def run() -> int:
    check_bin = sys.argv[1]
    state = MockState("shiori", "mihon-secret-token")

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            return

        def check_auth(self) -> bool:
            got = self.headers.get("Authorization", "")
            if got != state.expected_auth:
                self.send_response(401)
                self.send_header("WWW-Authenticate", 'Basic realm="Suwayomi"')
                self.end_headers()
                return False
            return True

        def send_json(self, payload, status: int = 200):
            body = json.dumps(payload).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def send_png(self, data: bytes):
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def read_body(self) -> bytes:
            length = int(self.headers.get("Content-Length", "0"))
            return self.rfile.read(length) if length > 0 else b""

        def do_GET(self):
            parsed = urlparse(self.path)
            path = parsed.path
            qs = parse_qs(parsed.query)

            if path.startswith("/redirect-trap"):
                self.send_response(302)
                self.send_header("Location", "https://attacker.invalid/leak")
                self.end_headers()
                return

            if not self.check_auth():
                return

            if path == "/api/v1/settings/about":
                self.send_json({
                    "name": "Suwayomi-Server",
                    "version": "v2.4.2373",
                    "revision": "r2373",
                    "buildType": "Stable",
                    "buildTime": 1767000000,
                })
                return

            if path == "/api/v1/test/toggle-legacy-repos":
                state.use_legacy_repo_graphql = qs.get("legacy", ["0"])[0] == "1"
                self.send_json({"legacy": state.use_legacy_repo_graphql})
                return

            if path == "/api/v1/test/stats":
                self.send_json({
                    "uploadedApks": state.uploaded_apks,
                    "lastSearch": state.last_search_payload,
                    "normalChapterFetches": state.normal_chapter_fetch_calls,
                    "opdsMetadataCalls": state.opds_metadata_calls,
                    "prefs": state.prefs,
                })
                return

            if path == "/api/v1/extension/list":
                if not state.repos and not state.installed:
                    self.send_json([])
                    return
                self.send_json([
                    {
                        "repo": state.repos[0] if state.repos else None,
                        "apkName": "tachiyomi-all.shioritest-v1.4.apk",
                        "iconUrl": f"/api/v1/extension/icon/{PKG_NAME}.png",
                        "name": "Shiori Mihon Test",
                        "pkgName": PKG_NAME,
                        "versionName": state.version_name,
                        "versionCode": state.version_code,
                        "lang": "all",
                        "isNsfw": False,
                        "installed": state.installed,
                        "hasUpdate": state.has_update,
                        "obsolete": False,
                    }
                ])
                return

            if path.startswith("/api/v1/extension/install/"):
                pkg = path.removeprefix("/api/v1/extension/install/")
                if pkg == PKG_NAME:
                    state.installed = True
                    state.has_update = True
                    self.send_response(201)
                    self.end_headers()
                    return
                self.send_response(404)
                self.end_headers()
                return

            if path.startswith("/api/v1/extension/update/"):
                pkg = path.removeprefix("/api/v1/extension/update/")
                if pkg == PKG_NAME and state.installed:
                    state.has_update = False
                    state.version_code = 13
                    state.version_name = "1.4.13"
                    self.send_response(200)
                    self.end_headers()
                    return
                self.send_response(404)
                self.end_headers()
                return

            if path.startswith("/api/v1/extension/uninstall/"):
                pkg = path.removeprefix("/api/v1/extension/uninstall/")
                if pkg == PKG_NAME:
                    state.installed = False
                    state.has_update = False
                    self.send_response(200)
                    self.end_headers()
                    return
                self.send_response(404)
                self.end_headers()
                return

            if path.startswith("/api/v1/extension/icon/"):
                self.send_png(ICON_PNG)
                return

            if path == "/api/v1/source/list":
                if not state.installed:
                    self.send_json([
                        {
                            "id": "0",
                            "name": "Local source",
                            "lang": "localsourcelang",
                            "iconUrl": "",
                            "supportsLatest": True,
                            "isConfigurable": False,
                            "isNsfw": False,
                            "displayName": "Local source",
                            "baseUrl": None,
                        }
                    ])
                    return
                self.send_json([
                    {
                        "id": "0",
                        "name": "Local source",
                        "lang": "localsourcelang",
                        "iconUrl": "",
                        "supportsLatest": True,
                        "isConfigurable": False,
                        "isNsfw": False,
                        "displayName": "Local source",
                        "baseUrl": None,
                    },
                    {
                        "id": SOURCE_ID_ZH,
                        "name": "栞漫画站",
                        "lang": "zh",
                        "iconUrl": f"/api/v1/extension/icon/{PKG_NAME}.png",
                        "supportsLatest": True,
                        "isConfigurable": True,
                        "isNsfw": False,
                        "displayName": "栞漫画站 (ZH)",
                        "baseUrl": state.prefs["mirror"],
                    },
                    {
                        "id": SOURCE_ID_FR,
                        "name": "栞漫画站 FR",
                        "lang": "fr",
                        "iconUrl": f"/api/v1/extension/icon/{PKG_NAME}.png",
                        "supportsLatest": False,
                        "isConfigurable": False,
                        "isNsfw": False,
                        "displayName": "栞漫画站 (FR)",
                        "baseUrl": "https://fr.example",
                    },
                ])
                return

            if path == f"/api/v1/source/{SOURCE_ID_ZH}/popular/1":
                self.send_json({
                    "mangaList": [
                        {
                            "id": 42,
                            "sourceId": SOURCE_ID_ZH,
                            "url": "/manga/shiori-chronicles",
                            "title": "栞之编年史",
                            "thumbnailUrl": "/api/v1/manga/42/thumbnail",
                            "initialized": False,
                        }
                    ],
                    "hasNextPage": False,
                })
                return

            if path == f"/api/v1/source/{SOURCE_ID_ZH}/latest/1":
                self.send_json({
                    "mangaList": [
                        {
                            "id": 43,
                            "sourceId": SOURCE_ID_ZH,
                            "url": "/manga/latest-work",
                            "title": "最新连载",
                            "thumbnailUrl": "/api/v1/manga/43/thumbnail",
                            "initialized": True,
                        }
                    ],
                    "hasNextPage": True,
                })
                return

            if path == f"/api/v1/source/{SOURCE_ID_ZH}/filters":
                self.send_json([
                    {"type": "Header", "filter": {"name": "筛选提示"}},
                    {"type": "Separator", "filter": {"name": ""}},
                    {"type": "Text", "filter": {"name": "作者", "state": ""}},
                    {"type": "CheckBox", "filter": {"name": "仅完结", "state": False}},
                    {"type": "TriState", "filter": {"name": "全彩", "state": 0}},
                    {
                        "type": "Select",
                        "filter": {
                            "name": "地区",
                            "values": ["全部", "日本", "国漫"],
                            "state": 0,
                        },
                    },
                    {
                        "type": "Sort",
                        "filter": {
                            "name": "排序",
                            "values": ["人气", "更新时间"],
                            "state": {"index": 0, "ascending": False},
                        },
                    },
                    {
                        "type": "Group",
                        "filter": {
                            "name": "题材",
                            "state": [
                                {"type": "TriState", "filter": {"name": "奇幻", "state": 0}},
                                {"type": "CheckBox", "filter": {"name": "冒险", "state": False}},
                            ],
                        },
                    },
                ])
                return

            if path == f"/api/v1/source/{SOURCE_ID_ZH}/preferences":
                self.send_json([
                    {
                        "type": "SwitchPreferenceCompat",
                        "props": {
                            "key": "hd_images",
                            "title": "高清原图",
                            "summary": "优先请求未压缩原图",
                            "currentValue": state.prefs["hd_images"],
                            "defaultValue": True,
                            "defaultValueType": "Boolean",
                            "enabled": True,
                            "visible": True,
                        },
                    },
                    {
                        "type": "ListPreference",
                        "props": {
                            "key": "mirror",
                            "title": "镜像节点",
                            "summary": state.prefs["mirror"],
                            "currentValue": state.prefs["mirror"],
                            "defaultValue": "https://mirror-a.example",
                            "defaultValueType": "String",
                            "entries": ["主站 A", "镜像 B"],
                            "entryValues": ["https://mirror-a.example", "https://mirror-b.example"],
                            "enabled": True,
                            "visible": True,
                        },
                    },
                    {
                        "type": "MultiSelectListPreference",
                        "props": {
                            "key": "tags",
                            "title": "偏好标签",
                            "summary": "多选过滤",
                            "currentValue": state.prefs["tags"],
                            "defaultValue": ["fantasy"],
                            "defaultValueType": "Set<String>",
                            "entries": ["奇幻", "科幻", "日常"],
                            "entryValues": ["fantasy", "sci-fi", "slice"],
                            "enabled": True,
                            "visible": True,
                        },
                    },
                    {
                        "type": "EditTextPreference",
                        "props": {
                            "key": "ua",
                            "title": "自定义 UA",
                            "summary": state.prefs["ua"],
                            "currentValue": state.prefs["ua"],
                            "defaultValue": "ShioriMihon/1.0",
                            "defaultValueType": "String",
                            "enabled": True,
                            "visible": True,
                        },
                    },
                ])
                return

            if path == "/api/v1/manga/42/full" or path == "/api/v1/manga/42":
                self.send_json({
                    "id": 42,
                    "sourceId": SOURCE_ID_ZH,
                    "url": "/manga/shiori-chronicles",
                    "title": "栞之编年史",
                    "thumbnailUrl": "/api/v1/manga/42/thumbnail",
                    "initialized": True,
                    "artist": "星野, 雾岛",
                    "author": "白川",
                    "description": "跨越图源生态的奇幻冒险。",
                    "genre": ["奇幻", "冒险"],
                    "status": "ONGOING",
                    "inLibrary": False,
                    "realUrl": "https://mirror-a.example/manga/shiori-chronicles",
                })
                return

            if path == "/api/v1/manga/42/chapters":
                self.send_json([
                    {
                        "id": 1001,
                        "url": "/manga/shiori-chronicles/ch-1",
                        "name": "第1话 启程",
                        "uploadDate": 1760000000000,
                        "chapterNumber": 1.0,
                        "scanlator": "栞汉化组",
                        "mangaId": 42,
                        "read": False,
                        "bookmarked": False,
                        "lastPageRead": 0,
                        "lastReadAt": 0,
                        "index": 1,
                        "pageCount": 3,
                        "realUrl": "https://mirror-a.example/manga/shiori-chronicles/ch-1",
                    },
                    {
                        "id": 1002,
                        "url": "/manga/shiori-chronicles/ch-2",
                        "name": "第2话 星海",
                        "uploadDate": 1761000000000,
                        "chapterNumber": 2.0,
                        "scanlator": "栞汉化组",
                        "mangaId": 42,
                        "read": False,
                        "bookmarked": False,
                        "lastPageRead": 0,
                        "lastReadAt": 0,
                        "index": 2,
                        "pageCount": 3 if (state.opds_metadata_calls > 0 or state.normal_chapter_fetch_calls > 0) else -1,
                        "realUrl": "https://mirror-a.example/manga/shiori-chronicles/ch-2",
                    },
                ])
                return

            if path == "/api/v1/manga/42/chapter/2":
                state.normal_chapter_fetch_calls += 1
                self.send_json({
                    "id": 1002,
                    "url": "/manga/shiori-chronicles/ch-2",
                    "name": "第2话 星海",
                    "mangaId": 42,
                    "read": False,
                    "lastPageRead": 0,
                    "lastReadAt": 0,
                    "index": 2,
                    "pageCount": 3,
                })
                return

            if path == "/api/opds/v1.2/series/42/chapter/2/metadata":
                state.opds_metadata_calls += 1
                self.send_json({"id": 1002, "pageCount": 3})
                return

            if path.startswith("/api/v1/manga/42/chapter/2/page/"):
                if qs.get("updateProgress") != ["false"]:
                    self.send_response(400)
                    self.end_headers()
                    return
                idx = int(path.rsplit("/", 1)[1])
                if 0 <= idx < len(PAGE_PNGS):
                    self.send_png(PAGE_PNGS[idx])
                    return

            if path == "/api/v1/manga/42/thumbnail":
                self.send_png(ICON_PNG)
                return

            self.send_response(404)
            self.end_headers()

        def do_POST(self):
            if not self.check_auth():
                return
            parsed = urlparse(self.path)
            path = parsed.path
            raw_body = self.read_body()

            if path == "/api/v1/extension/install":
                ctype = self.headers.get("Content-Type", "")
                if "multipart/form-data" not in ctype or b"PK\x03\x04" not in raw_body:
                    self.send_response(400)
                    self.end_headers()
                    return
                state.installed = True
                state.uploaded_apks.append(("uploaded", len(raw_body)))
                self.send_response(201)
                self.end_headers()
                return

            if path == f"/api/v1/source/{SOURCE_ID_ZH}/quick-search":
                qs = parse_qs(parsed.query)
                payload = json.loads(raw_body.decode("utf-8"))
                state.last_search_payload = {
                    "pageNum": qs.get("pageNum", [""])[0],
                    "body": payload,
                }
                self.send_json({
                    "mangaList": [
                        {
                            "id": 42,
                            "sourceId": SOURCE_ID_ZH,
                            "url": "/manga/shiori-chronicles",
                            "title": "栞之编年史",
                            "thumbnailUrl": "/api/v1/manga/42/thumbnail",
                            "initialized": True,
                        }
                    ],
                    "hasNextPage": False,
                })
                return

            if path == f"/api/v1/source/{SOURCE_ID_ZH}/preferences":
                payload = json.loads(raw_body.decode("utf-8"))
                pos = payload["position"]
                val = payload["value"]
                if pos == 0:
                    state.prefs["hd_images"] = val == "true"
                elif pos == 1:
                    state.prefs["mirror"] = val
                elif pos == 2:
                    state.prefs["tags"] = json.loads(val)
                elif pos == 3:
                    state.prefs["ua"] = val
                self.send_response(200)
                self.end_headers()
                return

            if path == "/api/graphql":
                req = json.loads(raw_body.decode("utf-8"))
                query = req.get("query", "")
                variables = req.get("variables") or {}

                if "fetchExtensions" in query:
                    self.send_json({"data": {"fetchExtensions": {"clientMutationId": None}}})
                    return

                if "extensionStores" in query or "ExtensionStore" in query:
                    if state.use_legacy_repo_graphql:
                        self.send_json({"errors": [{"message": "Unknown field extensionStores"}]})
                        return
                    if "addExtensionStore" in query:
                        url = variables["url"]
                        if url not in state.repos:
                            state.repos.append(url)
                        self.send_json({
                            "data": {
                                "addExtensionStore": {
                                    "extensionStore": {
                                        "name": "Keiyoushi",
                                        "badgeLabel": "KEIYOUSHI",
                                        "indexUrl": url,
                                        "isLegacy": False,
                                        "contactWebsite": "https://keiyoushi.github.io",
                                    }
                                }
                            }
                        })
                        return
                    if "removeExtensionStore" in query:
                        url = variables["url"]
                        state.repos = [r for r in state.repos if r != url]
                        self.send_json({
                            "data": {
                                "removeExtensionStore": {
                                    "clientMutationId": None
                                }
                            }
                        })
                        return
                    self.send_json({
                        "data": {
                            "extensionStores": {
                                "nodes": [
                                    {
                                        "name": "Keiyoushi",
                                        "badgeLabel": "KEIYOUSHI",
                                        "indexUrl": r,
                                        "isLegacy": False,
                                        "contactWebsite": "https://keiyoushi.github.io",
                                    }
                                    for r in state.repos
                                ]
                            }
                        }
                    })
                    return

                if "extensionRepos" in query:
                    if "setSettings" in query:
                        state.repos = list(variables["repos"])
                        self.send_json({
                            "data": {
                                "setSettings": {
                                    "settings": {"extensionRepos": state.repos}
                                }
                            }
                        })
                        return
                    self.send_json({"data": {"settings": {"extensionRepos": state.repos}}})
                    return

                if "mangas(" in query:
                    src = variables.get("sourceId")
                    murl = variables.get("url")
                    nodes = []
                    if src == SOURCE_ID_ZH and murl == "/manga/shiori-chronicles":
                        nodes.append({
                            "id": 42,
                            "url": "/manga/shiori-chronicles",
                            "sourceId": SOURCE_ID_ZH,
                            "title": "栞之编年史",
                        })
                    self.send_json({"data": {"mangas": {"nodes": nodes}}})
                    return

            self.send_response(404)
            self.end_headers()

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        env = os.environ.copy()
        env["SHIORI_MIHON_MOCK_URL"] = f"http://127.0.0.1:{port}"
        env["SHIORI_MIHON_MOCK_USER"] = "shiori"
        env["SHIORI_MIHON_MOCK_PASS"] = "mihon-secret-token"
        proc = subprocess.run([check_bin], env=env)
        return proc.returncode
    finally:
        server.shutdown()
        server.server_close()


if __name__ == "__main__":
    raise SystemExit(run())

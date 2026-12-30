#!/usr/bin/env python3
"""Generate or update Shiori's AltStore / LCSign compatible apps.json from GitHub Releases."""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import sys
import tempfile
import time
import urllib.error
import urllib.request
import zipfile
from pathlib import Path
from typing import Any

TAG_RE = re.compile(r"^shiori-v(\d+)(?:\.(\d+))?(?:\.(\d+))?$")
LINK_NEXT_RE = re.compile(r'<([^>]+)>;\s*rel="next"')

DEFAULT_REPO = "Astrolithia/Shiori"
DEFAULT_BRANCH = "altstore"
DEFAULT_BUNDLE_ID = "com.astrolithia.ShioriMobile"
DEFAULT_TINT_COLOR = "#D5203B"
USER_AGENT = "Shiori-AltStore-Source-Updater/1.0"


def github_headers() -> dict[str, str]:
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": USER_AGENT,
        "X-GitHub-Api-Version": "2022-11-28",
    }
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    return headers


def fetch_all_releases(repo: str) -> list[dict[str, Any]]:
    releases: list[dict[str, Any]] = []
    url: str | None = f"https://api.github.com/repos/{repo}/releases?per_page=100"
    headers = github_headers()

    while url:
        req = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(req, timeout=30) as resp:
            page = json.loads(resp.read().decode("utf-8"))
            if not isinstance(page, list):
                raise RuntimeError(f"Unexpected GitHub Releases response: {type(page).__name__}")
            releases.extend(page)
            link_header = resp.headers.get("Link", "")
            match = LINK_NEXT_RE.search(link_header)
            url = match.group(1) if match else None

    return releases


def parse_shiori_v2_tag(tag_name: str) -> tuple[int, int, int] | None:
    match = TAG_RE.match(tag_name or "")
    if not match:
        return None
    major = int(match.group(1))
    minor = int(match.group(2) or 0)
    patch = int(match.group(3) or 0)
    if major < 2:
        return None
    return (major, minor, patch)


def find_ios_ipa_asset(release: dict[str, Any]) -> dict[str, Any] | None:
    assets = release.get("assets") or []
    preferred = [a for a in assets if str(a.get("name", "")).endswith("-iOS.ipa")]
    if preferred:
        return preferred[0]
    fallback = [a for a in assets if str(a.get("name", "")).endswith(".ipa")]
    return fallback[0] if fallback else None


def inspect_ipa_metadata(download_url: str) -> dict[str, Any]:
    req = urllib.request.Request(download_url, headers={"User-Agent": USER_AGENT})
    with tempfile.NamedTemporaryFile(prefix="shiori-ipa-", suffix=".ipa", delete=False) as tmp:
        tmp_path = Path(tmp.name)
    try:
        with urllib.request.urlopen(req, timeout=120) as resp, tmp_path.open("wb") as out:
            while True:
                chunk = resp.read(1024 * 1024)
                if not chunk:
                    break
                out.write(chunk)

        with zipfile.ZipFile(tmp_path, "r") as zf:
            plist_candidates = [
                name
                for name in zf.namelist()
                if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)
            ]
            if not plist_candidates:
                raise RuntimeError(f"No Payload/*.app/Info.plist found in {download_url}")
            plist_data = plistlib.loads(zf.read(plist_candidates[0]))

        privacy = {
            key: str(value)
            for key, value in sorted(plist_data.items())
            if isinstance(key, str) and key.startswith("NS") and key.endswith("UsageDescription") and value
        }
        return {
            "bundleIdentifier": str(plist_data.get("CFBundleIdentifier", "")),
            "version": str(plist_data.get("CFBundleShortVersionString", "")),
            "buildVersion": str(plist_data.get("CFBundleVersion", "")),
            "minOSVersion": str(plist_data.get("MinimumOSVersion", "")),
            "privacy": privacy,
        }
    finally:
        tmp_path.unlink(missing_ok=True)


def clean_release_notes(body: str | None, version: str) -> str:
    text = (body or "").replace("\r\n", "\n").strip()
    if not text:
        return f"Shiori v{version}"

    cleaned_lines: list[str] = []
    for raw_line in text.split("\n"):
        line = re.sub(r"^#{1,6}\s+", "", raw_line)
        line = line.replace("**", "")
        cleaned_lines.append(line.rstrip())

    cleaned = "\n".join(cleaned_lines)
    cleaned = re.sub(r"\n{3,}", "\n\n", cleaned).strip()
    return cleaned or f"Shiori v{version}"


def load_existing_cache(
    existing_path: Path | None,
    bundle_id: str,
) -> tuple[dict[tuple[str, int], dict[str, Any]], dict[str, str], str | None]:
    if not existing_path or not existing_path.is_file():
        return {}, {}, None

    try:
        data = json.loads(existing_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return {}, {}, None

    apps = data.get("apps")
    if not isinstance(apps, list):
        return {}, {}, None

    app = next((a for a in apps if isinstance(a, dict) and a.get("bundleIdentifier") == bundle_id), None)
    if not app:
        return {}, {}, None

    cache: dict[tuple[str, int], dict[str, Any]] = {}
    versions = app.get("versions") or []
    for item in versions:
        if not isinstance(item, dict):
            continue
        url = item.get("downloadURL")
        size = item.get("size")
        version = item.get("version")
        build_version = item.get("buildVersion")
        min_os = item.get("minOSVersion")
        if (
            isinstance(url, str)
            and isinstance(size, int)
            and isinstance(version, str)
            and version
            and isinstance(build_version, str)
            and build_version
            and isinstance(min_os, str)
            and min_os
        ):
            cache[(url, size)] = {
                "version": version,
                "buildVersion": build_version,
                "minOSVersion": min_os,
            }

    privacy: dict[str, str] = {}
    raw_privacy = (app.get("appPermissions") or {}).get("privacy")
    if isinstance(raw_privacy, dict):
        privacy = {str(k): str(v) for k, v in sorted(raw_privacy.items()) if k and v}

    latest_cached_url = app.get("downloadURL") if isinstance(app.get("downloadURL"), str) else None
    return cache, privacy, latest_cached_url


def collect_candidate_releases(
    repo: str,
    expect_tag: str | None,
) -> list[tuple[dict[str, Any], dict[str, Any]]]:
    attempts = 4 if expect_tag else 1
    for attempt in range(attempts):
        releases = fetch_all_releases(repo)
        candidates: list[tuple[dict[str, Any], dict[str, Any]]] = []
        found_expected = not expect_tag

        for release in releases:
            if release.get("draft") or release.get("prerelease"):
                continue
            tag = str(release.get("tag_name") or "")
            if parse_shiori_v2_tag(tag) is None:
                continue
            asset = find_ios_ipa_asset(release)
            if not asset:
                continue
            if expect_tag and tag == expect_tag:
                found_expected = True
            candidates.append((release, asset))

        if found_expected or attempt == attempts - 1:
            candidates.sort(
                key=lambda pair: str(pair[0].get("published_at") or pair[0].get("created_at") or ""),
                reverse=True,
            )
            return candidates

        print(
            f"Waiting for IPA asset on expected release {expect_tag} (attempt {attempt + 1}/{attempts})...",
            file=sys.stderr,
        )
        time.sleep(5)

    return []


def build_source(
    repo: str,
    branch: str,
    bundle_id: str,
    max_versions: int,
    existing_path: Path | None,
    expect_tag: str | None,
) -> dict[str, Any]:
    cache, cached_privacy, latest_cached_url = load_existing_cache(existing_path, bundle_id)
    candidates = collect_candidate_releases(repo, expect_tag)[:max_versions]

    versions: list[dict[str, Any]] = []
    latest_privacy: dict[str, str] = {}

    for index, (release, asset) in enumerate(candidates):
        download_url = str(asset["browser_download_url"])
        size = int(asset["size"])
        published_at = str(release.get("published_at") or release.get("created_at") or "")
        body = release.get("body")
        tag = str(release.get("tag_name") or "")

        cached = cache.get((download_url, size))
        need_privacy = index == 0 and (not cached_privacy or latest_cached_url != download_url)

        if cached and not need_privacy:
            meta = cached
            if index == 0:
                latest_privacy = cached_privacy
        else:
            print(f"Inspecting IPA for {tag}: {download_url}", file=sys.stderr)
            inspected = inspect_ipa_metadata(download_url)
            if inspected["bundleIdentifier"] != bundle_id:
                print(
                    f"Skipping {tag}: bundleIdentifier={inspected['bundleIdentifier']!r} != {bundle_id!r}",
                    file=sys.stderr,
                )
                continue
            meta = {
                "version": inspected["version"],
                "buildVersion": inspected["buildVersion"],
                "minOSVersion": inspected["minOSVersion"],
            }
            if index == 0:
                latest_privacy = inspected["privacy"]

        version_str = meta["version"]
        versions.append(
            {
                "version": version_str,
                "buildVersion": meta["buildVersion"],
                "date": published_at,
                "localizedDescription": clean_release_notes(body, version_str),
                "downloadURL": download_url,
                "size": size,
                "minOSVersion": meta["minOSVersion"],
            }
        )

    if not versions:
        raise RuntimeError(f"No published Shiori v2+ iOS IPA releases found for {repo} ({bundle_id}).")

    latest = versions[0]
    raw_base = f"https://raw.githubusercontent.com/{repo}/{branch}"
    icon_url = f"{raw_base}/icon.png"
    source_url = f"{raw_base}/apps.json"

    return {
        "name": "Shiori",
        "identifier": "com.astrolithia.shiori.altstore",
        "sourceURL": source_url,
        "subtitle": "iOS / iPadOS 独立漫画与轻小说阅读器",
        "description": (
            "Shiori（栞）官方 iOS / iPadOS 订阅源。每次发布 GitHub Release 后自动更新，"
            "支持 LCSign、AltStore、SideStore、Feather、LiveContainer 等工具直接订阅与更新安装。"
        ),
        "iconURL": icon_url,
        "website": f"https://github.com/{repo}",
        "tintColor": DEFAULT_TINT_COLOR,
        "featuredApps": [bundle_id],
        "apps": [
            {
                "name": "Shiori",
                "bundleIdentifier": bundle_id,
                "developerName": "Astrolithia",
                "subtitle": "独立漫画与轻小说阅读器",
                "localizedDescription": (
                    "Shiori（栞）是面向 Apple 平台的独立漫画与轻小说阅读器，支持社区图源、"
                    "Mihon / Tachimanga 扩展与备份迁移、OPDS / Shiori Server、Komga / Kavita / "
                    "Suwayomi 书库、WebDAV 同步、漫画图像增强、页面 OCR 与生词本。"
                ),
                "iconURL": icon_url,
                "tintColor": DEFAULT_TINT_COLOR,
                "category": "entertainment",
                "version": latest["version"],
                "versionDate": latest["date"],
                "versionDescription": latest["localizedDescription"],
                "downloadURL": latest["downloadURL"],
                "size": latest["size"],
                "appPermissions": {
                    "entitlements": [],
                    "privacy": latest_privacy,
                },
                "versions": versions,
            }
        ],
        "news": [],
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate Shiori AltStore/LCSign apps.json")
    parser.add_argument("--repo", default=DEFAULT_REPO, help="GitHub repository (owner/name)")
    parser.add_argument("--branch", default=DEFAULT_BRANCH, help="Branch hosting apps.json and icon.png")
    parser.add_argument("--bundle-id", default=DEFAULT_BUNDLE_ID, help="Expected iOS CFBundleIdentifier")
    parser.add_argument("--max-versions", type=int, default=30, help="Maximum versions to retain")
    parser.add_argument("--existing", type=Path, default=None, help="Existing apps.json to use as metadata cache")
    parser.add_argument("--expect-tag", default=None, help="Wait briefly if this release tag's IPA is not yet visible")
    parser.add_argument("--output", type=Path, required=True, help="Output apps.json path")
    args = parser.parse_args()

    try:
        source = build_source(
            repo=args.repo,
            branch=args.branch,
            bundle_id=args.bundle_id,
            max_versions=args.max_versions,
            existing_path=args.existing,
            expect_tag=args.expect_tag or None,
        )
    except (urllib.error.URLError, RuntimeError, zipfile.BadZipFile) as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(
        json.dumps(source, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    latest = source["apps"][0]["versions"][0]
    print(
        f"Wrote {args.output} ({len(source['apps'][0]['versions'])} versions; "
        f"latest: {latest['version']} build {latest['buildVersion']})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

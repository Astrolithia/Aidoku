#!/bin/bash
# Layered macOS QA verification pipeline for Shiori:
#   L1: Fast Swift unit/layout checks (zero GUI interference, ~10-20s)
#   L3: Automated multi-page macOS window screenshots via Accessibility (zero passwords, ~10s)
#   L4: Optional targeted Skydive real-user exploratory QA (--with-skydive)
set -euo pipefail

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

app_name="Shiori"
bundle_id="com.astrolithia.ShioriMac"
out_dir="/tmp/shiori-layered-qa/$(date +%Y%m%d-%H%M%S)"
run_l1=true
run_l3=true
pages="书库,历史,生词与笔记,下载,浏览,Komga,Kavita"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app) app_name="${2:-}"; shift 2 ;;
        --bundle-id) bundle_id="${2:-}"; shift 2 ;;
        --out) out_dir="${2:-}"; shift 2 ;;
        --pages) pages="${2:-}"; shift 2 ;;
        --skip-l1) run_l1=false; shift ;;
        --skip-l3) run_l3=false; shift ;;
        -h|--help)
            cat <<'USAGE'
Usage: scripts/qa-mac-layered.sh [options]

Options:
  --app <name>         Target app name for window capture (default: Shiori)
  --bundle-id <id>     Target bundle ID (default: com.astrolithia.ShioriMac)
  --out <dir>          Output directory for L1 logs + L3 screenshots
  --pages <csv>        Comma-separated sidebar titles to capture in L3
                       (default: 书库,历史,生词与笔记,下载,浏览,Komga,Kavita)
  --skip-l1            Skip L1 Swift automated checks
  --skip-l3            Skip L3 automated multi-page screenshot capture
USAGE
            exit 0
            ;;
        *) fail "unknown option: $1" ;;
    esac
done

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd -- "$repo"
mkdir -p -- "$out_dir"

summary_file="$out_dir/summary.md"
{
    printf '# Shiori Layered QA Summary\n\n'
    printf -- '- **Timestamp**: `%s`\n' "$(date -Iseconds)"
    printf -- '- **Target**: `%s` (`%s`)\n' "$app_name" "$bundle_id"
    printf -- '- **Output Dir**: `%s`\n\n' "$out_dir"
} >"$summary_file"

# ---------------- L1: Automated Swift Checks ----------------
if $run_l1; then
    printf '== [L1] Running fast Swift automated checks ==\n'
    l1_start=$(date +%s)
    l1_log="$out_dir/l1-checks.log"
    : >"$l1_log"
    l1_status="PASS"

    for script in scripts/check-reading-stats-and-layout.sh scripts/check-mihon.sh; do
        if [[ -x $script ]]; then
            printf '  -> %s\n' "$script"
            if ! "./$script" >>"$l1_log" 2>&1; then
                l1_status="FAIL ($script)"
                tail -n 30 "$l1_log" >&2
                break
            fi
        fi
    done

    l1_elapsed=$(( $(date +%s) - l1_start ))
    printf '== [L1] %s (%ss) ==\n' "$l1_status" "$l1_elapsed"
    {
        printf '## L1 · Automated Swift Checks (`%s`, %ss)\n\n' "$l1_status" "$l1_elapsed"
        printf -- '- Log: `%s`\n\n' "$l1_log"
    } >>"$summary_file"

    [[ $l1_status == "PASS" ]] || exit 1
fi

# ---------------- L3: Automated Window Screenshot Capture ----------------
if $run_l3; then
    printf '== [L3] Capturing multi-page macOS screenshots (%s) ==\n' "$pages"
    l3_start=$(date +%s)
    capture_bin="$HOME/.agents/skills/skydive-qa/bin/capture-window"
    [[ -x $capture_bin ]] || fail "capture-window helper missing at $capture_bin"

    swift - "$bundle_id" "$app_name" "$pages" "$out_dir" "$capture_bin" <<'SWIFT'
import Cocoa
import ApplicationServices
import Foundation

let args = CommandLine.arguments
let bundleID = args[1]
let appName = args[2]
let pageNames = args[3].split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
let outDir = args[4]
let captureBin = args[5]

guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }) else {
    fputs("Error: \(bundleID) is not running.\n", stderr)
    exit(1)
}

app.activate(options: [.activateAllWindows])
Thread.sleep(forTimeInterval: 0.5)
let axApp = AXUIElementCreateApplication(app.processIdentifier)

func attrString(_ el: AXUIElement, _ key: String) -> String {
    var ref: CFTypeRef?
    AXUIElementCopyAttributeValue(el, key as CFString, &ref)
    return ref as? String ?? ""
}

func collectRows(_ el: AXUIElement, depth: Int = 0, out: inout [AXUIElement]) {
    if depth > 16 { return }
    if attrString(el, kAXRoleAttribute) == "AXRow" {
        out.append(el)
        return
    }
    var ch: CFTypeRef?
    if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ch) == .success,
       let arr = ch as? [AXUIElement] {
        for c in arr { collectRows(c, depth: depth + 1, out: &out) }
    }
}

func containsLabel(_ el: AXUIElement, target: String, depth: Int = 0) -> Bool {
    if depth > 6 { return false }
    let v = attrString(el, kAXValueAttribute)
    let t = attrString(el, kAXTitleAttribute)
    let d = attrString(el, kAXDescriptionAttribute)
    if v == target || t == target || d == target { return true }
    var ch: CFTypeRef?
    if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ch) == .success,
       let arr = ch as? [AXUIElement] {
        for c in arr {
            if containsLabel(c, target: target, depth: depth + 1) { return true }
        }
    }
    return false
}

func selectRow(_ row: AXUIElement) -> Bool {
    if AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success {
        return true
    }
    var posRef: CFTypeRef?; var sizeRef: CFTypeRef?
    AXUIElementCopyAttributeValue(row, kAXPositionAttribute as CFString, &posRef)
    AXUIElementCopyAttributeValue(row, kAXSizeAttribute as CFString, &sizeRef)
    var pos = CGPoint.zero; var size = CGSize.zero
    if let p = posRef { AXValueGetValue(p as! AXValue, .cgPoint, &pos) }
    if let s = sizeRef { AXValueGetValue(s as! AXValue, .cgSize, &size) }
    guard size.width > 4, size.height > 4 else { return false }
    let center = CGPoint(x: pos.x + size.width * 0.35, y: pos.y + size.height / 2)
    let src = CGEventSource(stateID: .hidSystemState)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: center, mouseButton: .left)?.post(tap: .cghidEventTap)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: center, mouseButton: .left)?.post(tap: .cghidEventTap)
    return true
}

func capture(_ path: String) -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: captureBin)
    p.arguments = [path, "--app", appName, "--mode", "window"]
    try? p.run()
    p.waitUntilExit()
    return p.terminationStatus == 0
}

var wRef: CFTypeRef?
AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &wRef)
let allWindows = (wRef as? [AXUIElement]) ?? []
func windowArea(_ el: AXUIElement) -> CGFloat {
    guard attrString(el, kAXRoleAttribute) == "AXWindow" else { return 0 }
    var sRef: CFTypeRef?
    AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sRef)
    var sz = CGSize.zero
    if let sv = sRef { AXValueGetValue(sv as! AXValue, .cgSize, &sz) }
    return sz.width * sz.height
}
guard let mainWin = allWindows.max(by: { windowArea($0) < windowArea($1) }), windowArea(mainWin) > 0 else {
    fputs("Error: no visible AXWindow for \(bundleID).\n", stderr)
    exit(1)
}

var rows: [AXUIElement] = []
collectRows(mainWin, out: &rows)

for (idx, page) in pageNames.enumerated() {
    let file = "\(outDir)/\(String(format: "%02d", idx + 1))-\(page).png"
    if let row = rows.first(where: { containsLabel($0, target: page) }) {
        _ = selectRow(row)
        Thread.sleep(forTimeInterval: 0.7)
        let ok = capture(file)
        print("CAPTURED \(page) ok=\(ok) -> \(file)")
    } else {
        print("SKIPPED \(page) (sidebar row not found)")
    }
}
SWIFT

    l3_elapsed=$(( $(date +%s) - l3_start ))
    printf '== [L3] Done (%ss) ==\n' "$l3_elapsed"
    {
        printf '## L3 · Multi-Page Visual Capture (%ss)\n\n' "$l3_elapsed"
        for png in "$out_dir"/*.png; do
            [[ -f $png ]] || continue
            printf -- '- `%s`\n' "$png"
        done
        printf '\n'
    } >>"$summary_file"
fi

printf 'Summary: %s\n' "$summary_file"

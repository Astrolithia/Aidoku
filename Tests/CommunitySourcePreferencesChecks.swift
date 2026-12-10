import AidokuMacRunner
import Foundation

/// Portable checks using the pinned Runner's actual Setting model, without opening or running an extension.
@main
struct CommunitySourcePreferencesChecks {
    static func main() throws {
        let suite = "aidoku-source-settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let json = Data(#"""
        [
          {"type":"group","title":"圖片","items":[
            {"type":"switch","key":"commentButtons.inDetail","title":"評論按鈕","default":true},
            {"type":"select","key":"image.quality","title":"畫質","values":["low","high","high"],"titles":["低畫質","高畫質"],"default":"low","notification":"quality","refreshes":["content","settings"]},
            {"type":"select","key":"image.format","title":"格式","values":["","jpeg"],"default":"unknown"}
          ]},
          {"type":"page","title":"可選功能","requires":"login","items":[
            {"type":"switch","key":"autoCheckin","title":"自動簽到","requires":"image.quality == high && true","requiresFalse":"locked == yes","default":false},
            {"type":"switch","key":"invalidRule","title":"Invalid","requiresFalse":"x || y"}
          ]},
          {"type":"login","key":"login","title":"登入","method":"basic"},
          {"type":"switch","key":"login.password","title":"Protected key"},
          {"type":"switch","key":"auth_token","title":"Protected token"},
          {"type":"switch","key":"profile","title":"Protected profile"},
          {"type":"login","key":"conflict","title":"登入","method":"basic"},
          {"type":"switch","key":"conflict","title":"Duplicate login key"},
          {"type":"switch","key":"protectedToggle","title":"Protected switch","authToDisable":true},
          {"type":"select","key":"protectedSelect","title":"Protected select","values":["all"],"authToOpen":true},
          {"type":"page","title":"Protected page","authToOpen":true,"items":[
            {"type":"switch","key":"protectedChild","title":"Protected child"}
          ]},
          {"type":"select","key":"emptyOptions","values":[]}
        ]
        """#.utf8)
        let settings = try JSONDecoder().decode([Setting].self, from: json)
        let scope = CommunitySourcePreferences.Scope(sourceID: "zh.example", installedIDs: ["zh.example", "en.example"])
        let preferences = CommunitySourcePreferences(settings: settings, scope: scope)
        let controls = preferences.groups.flatMap(\.controls)
        try require(preferences.groups.map(\.title) == ["圖片", "可選功能"], "preserve normal groups and nested page titles")
        try require(controls.map(\.id) == ["commentButtons.inDetail", "image.quality", "image.format", "autoCheckin", "invalidRule"],
                    "support only ordinary controls and avoid protected or ambiguous settings")
        try require(preferences.hasUnsupportedSettings, "explain omitted settings")
        let toggle = controls[0], quality = controls[1], checkin = controls[3], invalidRule = controls[4]
        guard case .select(let choices, _) = quality.kind else { throw Failure(reason: "missing select choices") }
        try require(choices.map(\.id) == ["low", "high"] && choices.map(\.title) == ["低畫質", "高畫質"], "keep plugin IDs and labels, not duplicate values")
        try require(quality.notification == "quality" && quality.refreshesSettings, "carry only settings reload and plugin notification metadata")
        try require(preferences.values(in: defaults)[toggle.id] == .toggle(true), "missing toggle uses declared default")
        try require(preferences.values(in: defaults)["image.format"] == .selection(""), "invalid default falls back to a legitimate empty choice")
        try require(defaults.object(forKey: "zh.example.image.quality") == nil, "viewing settings doesn't write defaults")

        defaults.set("other", forKey: "en.example.image.quality")
        defaults.set("reader-value", forKey: "reader.community.direction")
        try require(preferences.store(.toggle(false), for: toggle.id, in: defaults), "toggle is stored in the Runner namespace")
        try require(defaults.object(forKey: "zh.example.commentButtons.inDetail") as? Bool == false, "persist a real boolean")
        try require(!preferences.store(.selection("not-offered"), for: quality.id, in: defaults), "reject undeclared IDs")
        try require(!preferences.store(.toggle(true), for: quality.id, in: defaults), "reject the wrong value type")
        try require(preferences.store(.selection("high"), for: quality.id, in: defaults), "single select stores the plugin ID")
        try require(defaults.string(forKey: "zh.example.image.quality") == "high", "not the displayed title")
        try require(defaults.string(forKey: "en.example.image.quality") == "other", "leave other sources untouched")
        try require(defaults.string(forKey: "reader.community.direction") == "reader-value", "leave app settings untouched")
        try require(CommunitySourcePreferences(settings: settings, scope: scope).values(in: defaults)[quality.id] == .selection("high"),
                    "new panel reloads saved configuration")

        try require(!preferences.isEnabled(checkin, in: defaults) && !preferences.store(.toggle(true), for: checkin.id, in: defaults),
                    "inherit the parent page's requirements and enforce them on write")
        var signedInScope = scope
        signedInScope.activeLoginKey = "login"
        let signedIn = CommunitySourcePreferences(settings: settings, scope: signedInScope)
        try require(signedIn.isEnabled(checkin, in: defaults) && signedIn.store(.toggle(true), for: checkin.id, in: defaults),
                    "an in-memory login enables dependent settings without storing a login flag")
        try require(defaults.object(forKey: "zh.example.login") == nil && !preferences.isEnabled(checkin, in: defaults),
                    "dropping the session disables dependent settings but preserves the ordinary choice")
        defaults.set(true, forKey: "zh.example.login")
        try require(preferences.isEnabled(checkin, in: defaults), "account for Runner truth values and child conjunctions")
        defaults.set("yes", forKey: "zh.example.locked")
        try require(!preferences.isEnabled(checkin, in: defaults), "honor requiresFalse")
        try require(!preferences.isEnabled(invalidRule, in: defaults), "don't bypass an unrecognized condition")
        try require(!preferences.store(.toggle(true), for: "login.password", in: defaults), "ordinary editor cannot touch credentials")
        let overlap = CommunitySourcePreferences.Scope(sourceID: "zh.example", installedIDs: ["zh.example", "zh.example.image"])
        try require(overlap.key("image.quality") == nil && overlap.key("commentButtons.inDetail") != nil,
                    "deny settings that alias another installed source's namespace")
        try require(!preferences.store(.selection("low"), for: quality.id, using: overlap, in: defaults), "recheck overlap after the panel loaded")
        try require(CommunitySourcePreferences.Scope(sourceID: "reader.community", installedIDs: ["reader.community"]).key("direction") == nil,
                    "block reserved application prefixes")
        print("Community source preference checks passed")
    }

    private static func require(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}

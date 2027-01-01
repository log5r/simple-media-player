import Foundation
import Testing

struct LocalizationTests {
    @Test(arguments: ["en", "ja"])
    func instrumentDisplayAndAccessibilityAreLocalized(language: String) throws {
        let bundle = try localizedBundle(language)
        let labels = [
            "Song structure and pace": "曲構成と勢い",
            "Vocals": "ボーカル", "Drums": "ドラム", "Bass": "ベース", "Other instruments": "その他の楽器",
            "Activity unavailable": "活動区間を解析できません", "No activity detected": "検出なし",
            "Inactive": "演奏なし", "Active": "演奏中",
            "Choose song structure or instrument activity": "曲構成、またはボーカルや楽器の活動区間の表示を選びます"
        ]
        for (key, translation) in labels {
            let localized = bundle.localizedString(forKey: key, value: nil, table: nil)
            #expect(localized == (language == "ja" ? translation : key))
        }
        let format = bundle.localizedString(forKey: "Active %d%%", value: nil, table: nil)
        #expect(String(format: format, 75) == (language == "ja" ? "演奏中 75%" : "Active 75%"))
    }

    @Test(arguments: ["en", "ja"])
    func videoControlsAndThumbnailsAreLocalized(language: String) throws {
        let bundle = try localizedBundle(language)
        let translations = [
            "Audio and Subtitles": "音声と字幕",
            "Audio Track": "音声トラック",
            "Subtitles": "字幕",
            "Start Picture in Picture": "ピクチャ・イン・ピクチャを開始",
            "Stop Picture in Picture": "ピクチャ・イン・ピクチャを終了",
            "Video thumbnail": "ビデオのサムネイル",
            "Playback Position": "再生位置"
        ]
        for (key, translation) in translations {
            let localized = bundle.localizedString(forKey: key, value: nil, table: nil)
            #expect(localized == (language == "ja" ? translation : key))
        }
    }

    @Test(arguments: ["en", "ja"])
    func bulkEditAccessibilityIncludesTheSelectionCount(language: String) throws {
        let bundle = try localizedBundle(language)
        let format = bundle.localizedString(forKey: "Edit Selected, %lld selected", value: nil, table: nil)
        #expect(String(format: format, 2) == (language == "ja" ? "選択した2件を編集" : "Edit Selected, 2 selected"))
    }

    @Test(arguments: ["en", "ja"])
    func playerAccessibilityLabelsHaveLocalizedResources(language: String) throws {
        let bundle = try localizedBundle(language)
        let expected = language == "ja"
            ? ["Key": "キー", "Speed": "速度", "On": "オン", "Off": "オフ"]
            : ["Key": "Key", "Speed": "Speed", "On": "On", "Off": "Off"]

        for (key, value) in expected {
            #expect(bundle.localizedString(forKey: key, value: nil, table: nil) == value)
        }
        // The LED faceplate uses the same English legends in both languages.
        for legend in ["KEY", "BPM", "EQ"] {
            #expect(bundle.localizedString(forKey: legend, value: nil, table: nil) == legend)
        }
    }

    @Test(arguments: ["en", "ja"])
    func phoneNavigationAndAccessibilityAreLocalized(language: String) throws {
        let bundle = try localizedBundle(language)
        let expected = language == "ja"
            ? ["Now Playing": "再生中", "Up Next": "次に再生", "Display": "表示",
               "Output Device": "出力先", "Playback Adjustments": "再生の調整",
               "Open the playback deck": "再生デッキを開きます", "Select": "選択",
               "Mute": "ミュート", "Unmute": "ミュート解除", "Stopped": "停止中"]
            : ["Now Playing": "Now Playing", "Up Next": "Up Next", "Display": "Display",
               "Output Device": "Output Device", "Playback Adjustments": "Playback Adjustments",
               "Open the playback deck": "Open the playback deck", "Select": "Select",
               "Mute": "Mute", "Unmute": "Unmute", "Stopped": "Stopped"]
        for (key, value) in expected {
            #expect(bundle.localizedString(forKey: key, value: nil, table: nil) == value)
        }
    }

    @Test(arguments: ["en", "ja"])
    func musicPermissionExplanationIsBundledForEachLanguage(language: String) throws {
        let bundle = try localizedBundle(language)
        let strings = try stringTable("InfoPlist", in: bundle)
        let explanation = try #require(strings["NSAppleEventsUsageDescription"])
        let expected = language == "ja"
            ? "Musicライブラリから曲情報を読み取るために使用します。"
            : "Used to read song information from your Music library."

        #expect(explanation == expected)
        #expect(bundle.localizedString(
            forKey: "NSAppleEventsUsageDescription",
            value: nil,
            table: "InfoPlist"
        ) == expected)
    }

    @Test(arguments: ["en", "ja"])
    func musicLibraryPermissionExplanationIsBundledForEachLanguage(language: String) throws {
        let bundle = try localizedBundle(language)
        let strings = try stringTable("InfoPlist", in: bundle)
        let explanation = try #require(strings["NSAppleMusicUsageDescription"])
        let expected = language == "ja"
            ? "Musicライブラリの曲を再生・取り込みするために使用します。"
            : "Used to play and import songs from your Music library."

        #expect(explanation == expected)
    }

    @Test(arguments: ["en", "ja"])
    func musicLibraryEntryPointsAreLocalized(language: String) throws {
        let bundle = try localizedBundle(language)
        let expected = language == "ja"
            ? ["Play from Music…": "Musicから再生…", "Import from Music…": "Musicから取り込み…",
               "Preparing Music Songs": "Musicの曲を準備中", "Open Settings": "設定を開く",
               "This song is protected and cannot be used.": "この曲は保護されているため使用できません。"]
            : ["Play from Music…": "Play from Music…", "Import from Music…": "Import from Music…",
               "Preparing Music Songs": "Preparing Music Songs", "Open Settings": "Open Settings",
               "This song is protected and cannot be used.": "This song is protected and cannot be used."]
        for (key, value) in expected {
            #expect(bundle.localizedString(forKey: key, value: nil, table: nil) == value)
        }
    }

    @Test(arguments: ["en", "ja"])
    func playbackQueueLyricsAndVideoResumeAreLocalized(language: String) throws {
        let bundle = try localizedBundle(language)
        let translations = [
            "Clear Queue": "キューをクリア",
            "Follow Current Line": "現在の行に戻る",
            "Play Last": "最後に再生",
            "Play Next": "次に再生",
            "Queue is Empty": "キューは空です",
            "Queue options for %lld, %@": "%lld番目、%@のキュー操作",
            "Remove from Queue": "キューから取り除く",
            "Repeat Off": "リピートオフ",
            "Repeat All": "全曲リピート",
            "Repeat One": "1曲リピート",
            "Resume Video?": "動画を続きから再生しますか？",
            "Resume from %@": "%@から再生",
            "Seek to %@": "%@に移動",
            "Shuffle Off": "シャッフルオフ",
            "Shuffle On": "シャッフルオン",
            "Start from Beginning": "先頭から再生"
        ]
        for (key, translation) in translations {
            let localized = bundle.localizedString(forKey: key, value: nil, table: nil)
            #expect(localized == (language == "ja" ? translation : key))
        }
    }

    @Test func musicAccessErrorsHaveJapaneseTranslations() throws {
        let bundle = try localizedBundle("ja")
        let strings = try stringTable("Localizable", in: bundle)

        for key in [
            "Could not prepare Music library access.",
            "Music library access failed.",
            "Music library metadata could not be read; embedded metadata was used instead: %@",
            "Music access is not allowed. Allow access in Settings to use songs from your Music library.",
            "Music access is restricted on this device.",
            "This song is not downloaded to this device.",
            "Imported %d songs from Music.",
            "“%@” is already in your library.",
            "“%@” was converted to AAC.",
            "Could not play “%@”: %@"
        ] {
            let translation = try #require(strings[key], "Missing Japanese translation: \(key)")
            #expect(!translation.isEmpty)
            #expect(translation != key)
        }
    }

    @Test(arguments: ["en", "ja"])
    func musicAnalysisAndImportMessagesPreserveSubstitutedValues(language: String) throws {
        let bundle = try localizedBundle(language)
        let single = bundle.localizedString(forKey: "Imported 1 file.", value: nil, table: nil)
        #expect(single == (language == "ja" ? "1件のファイルを取り込みました。" : "Imported 1 file."))
        let multiple = bundle.localizedString(forKey: "Imported %d files.", value: nil, table: nil)
        #expect(String(format: multiple, 3) == (language == "ja" ? "3件のファイルを取り込みました。" : "Imported 3 files."))

        let pitchFormat = bundle.localizedString(forKey: "Key%+d", value: nil, table: nil)
        #expect(String(format: pitchFormat, 2) == (language == "ja" ? "キー+2" : "Key+2"))
        #expect(String(format: pitchFormat, -2) == (language == "ja" ? "キー-2" : "Key-2"))

        let analysisFormat = bundle.localizedString(
            forKey: "KEY %@, %@ BPM. %@", value: nil, table: nil
        )
        let analysis = String(format: analysisFormat, "C", "120", "Status")
        #expect(analysis == (language == "ja" ? "キー C、120 BPM。Status" : "KEY C, 120 BPM. Status"))

        let warningFormat = bundle.localizedString(
            forKey: "Music library metadata could not be read; embedded metadata was used instead: %@",
            value: nil,
            table: nil
        )
        let warning = String(format: warningFormat, "Error 123")
        let expectedWarning = language == "ja"
            ? "Musicライブラリから曲情報を読み取れなかったため、埋め込みメタデータを使用しました: Error 123"
            : "Music library metadata could not be read; embedded metadata was used instead: Error 123"
        #expect(warning == expectedWarning)
    }

    @Test func japaneseFormatsPreserveEnglishArgumentPositionsAndTypes() throws {
        let english = try localizedBundle("en")
        let japanese = try stringTable("Localizable", in: localizedBundle("ja"))
        #expect(!japanese.isEmpty)

        for (key, translation) in japanese {
            // English source strings may be omitted from the compiled table and use the key as fallback.
            let source = english.localizedString(forKey: key, value: nil, table: nil)
            #expect(
                try formatArguments(in: translation) == formatArguments(in: source),
                "Format arguments differ for: \(key)"
            )
        }
    }

    private func localizedBundle(_ language: String) throws -> Bundle {
        #expect(Bundle.main.localizations.contains(language))
        let url = try #require(Bundle.main.url(forResource: language, withExtension: "lproj"))
        return try #require(Bundle(url: url))
    }

    private func stringTable(_ name: String, in bundle: Bundle) throws -> [String: String] {
        let url = try #require(bundle.url(forResource: name, withExtension: "strings"))
        let propertyList = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try #require(propertyList as? [String: String])
    }

    private func formatArguments(in format: String) throws -> [String] {
        let pattern = #"%%|%(?:(\d+)\$)?[-+ #0]*(?:\d+)?(?:\.\d+)?(hh|ll|h|l|j|z|t|L)?([@diuoxXfFeEgGaAcCsSpn])"#
        let expression = try NSRegularExpression(pattern: pattern)
        let text = format as NSString
        var nextPosition = 1
        var arguments: [String] = []

        for match in expression.matches(in: format, range: NSRange(location: 0, length: text.length)) {
            guard text.substring(with: match.range) != "%%" else { continue }
            let positionRange = match.range(at: 1)
            let position: Int
            if positionRange.location == NSNotFound {
                position = nextPosition
                nextPosition += 1
            } else {
                position = try #require(Int(text.substring(with: positionRange)))
            }
            let lengthRange = match.range(at: 2)
            let length = lengthRange.location == NSNotFound ? "" : text.substring(with: lengthRange)
            let conversion = text.substring(with: match.range(at: 3))
            arguments.append("\(position):\(length)\(conversion)")
        }
        return arguments.sorted()
    }
}

extension LocalizationTests {
    @Test(arguments: ["en", "ja"])
    func smartPlaylistAndOriginalKeyAccessibility(language: String) throws {
        let bundle = try localizedBundle(language)
        let translations = [
            "Save as Smart Playlist": "スマートプレイリストとして保存",
            "Smart Playlist": "スマートプレイリスト",
            "Edit Smart Playlist": "スマートプレイリストを編集",
            "Original Tempo and Key": "原曲のテンポとキー",
            "Minimum BPM": "BPMの下限",
            "Maximum BPM": "BPMの上限",
            "Tonic": "主音",
            "Major": "長調",
            "Minor": "短調",
            "Note C": "シー",
            "F sharp or G flat": "エフシャープまたはジーフラット",
            "Not Analyzed": "未解析",
            "Analysis Failed": "解析失敗"
        ]
        for (key, translation) in translations {
            let localized = bundle.localizedString(forKey: key, value: nil, table: nil)
            #expect(localized == (language == "ja" ? translation : key))
        }
    }
}

extension LocalizationTests {
    @Test(arguments: ["en", "ja"])
    func practiceAndDiscoveryControlsAreLocalized(language: String) throws {
        let bundle = try localizedBundle(language)
        let translations = [
            "Practice": "練習", "Set A": "A点を設定", "Set B": "B点を設定",
            "Snap to Beat": "拍に合わせる", "Current Section": "現在のセクション",
            "Add Cue Point": "キューポイントを追加", "Jump to %@": "%@に移動",
            "Smart Shuffle": "スマートシャッフル", "Smart Shuffle On": "スマートシャッフルオン",
            "Clear Listening History": "再生履歴を消去", "Similar Songs": "似ている曲",
            "Instrument activity": "楽器の活動区間", "%lld%% match · %@": "一致度%lld%%・%@"
        ]
        for (key, translation) in translations {
            let localized = bundle.localizedString(forKey: key, value: nil, table: nil)
            #expect(localized == (language == "ja" ? translation : key))
        }
    }
}

import Foundation

extension MCPTools {
    static var audioStudioToolDefinitions: [[String: Any]] {
        [
            tool("generate_voiceover_from_captions", "Generate voiceover from captions",
                 "Synthesizes 3-tier TTS voiceover from timeline captions, SRT/VTT, or cues with strict_sync (0.85x-1.25x) or natural_flow, normalizes to -16 LUFS, places on timeline, and optionally auto-ducks BGM.",
                 ["sync_mode": ["type": "string", "enum": ["strict_sync", "natural_flow"], "description": "Timing mode (default strict_sync)."],
                  "backend": ["type": "string", "enum": VoiceoverTTSBackend.allCases.map(\.rawValue), "description": "TTS tier backend."],
                  "voice": str("Voice or language code (e.g. vi-VN, Kore)."),
                  "srt_text": str("Optional SRT/VTT subtitle text."),
                  "cues": ["type": "array", "items": ["type": "object"], "description": "Optional [{start,end,text,speaker,style}] cues."],
                  "style": str("Optional style prompt for Gemini 3.8 TTS."),
                  "auto_duck_bgm": ["type": "boolean", "description": "Duck BGM under voice (default true)."],
                  "session_id": str("Optional session lease id.")]),
            tool("generate_bgm", "Generate BGM (ACE-Step 1.5)",
                 "Generates commercial-safe background music (15-240s) via ACE-Step 1.5 (MIT) or Lyria 3.5, indexes AssetRegistry, and places on BGM track with optional auto-duck and beat sync.",
                 ["prompt": str("Music genre, mood & instrumentation prompt."),
                  "lyrics": str("Optional lyrics or [inst]."),
                  "duration_sec": num("Duration in seconds (15...240)."),
                  "bpm": num("Tempo in BPM (40...240)."),
                  "backend": ["type": "string", "enum": BGMGenerationBackend.allCases.map(\.rawValue), "description": "BGM backend."],
                  "auto_duck_bgm": ["type": "boolean", "description": "Auto-duck under voice (default true)."],
                  "beat_sync": ["type": "boolean", "description": "Beat-sync V1 cuts (default false)."],
                  "start_time": num("Timeline start in seconds (default 0)."),
                  "session_id": str("Optional session lease id.")],
                 required: ["prompt"]),
            tool("generate_sfx", "Generate SFX (Stable Audio Open 1.0)",
                 "Generates 44.1kHz stereo SFX/Foley (1-47s) via Stable Audio Open 1.0, logs Community License notice, indexes AssetRegistry, and optionally places at align_time.",
                 ["prompt": str("Sound effect description."),
                  "duration_sec": num("Duration in seconds (1...47, default 2.5)."),
                  "tags": ["type": "array", "items": ["type": "string"], "description": "AssetRegistry tags (whoosh, pop, riser, click)."],
                  "align_time": num("Optional timeline placement timestamp in seconds."),
                  "gain_db": num("Gain in dB (default -6)."),
                  "session_id": str("Optional session lease id.")],
                 required: ["prompt"]),
        ]
    }

    static func callAudioStudioTool(
        _ name: String,
        _ args: [String: Any],
        model: EditorModel,
        who: String,
        draft: MCPDraft?
    ) async throws -> [[String: Any]]? {
        func json(_ obj: Any) -> [[String: Any]] {
            let d = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return [["type": "text", "text": String(data: d, encoding: .utf8) ?? "{}"]]
        }

        let prefs = AudioStudioPrefs.load()
        switch name {
        case "generate_voiceover_from_captions":
            let p0 = draft?.project ?? model.project
            var cues: [VoiceoverCue] = []
            if let rawCues = args["cues"] as? [[String: Any]], !rawCues.isEmpty {
                for row in rawCues {
                    if let txt = row["text"] as? String, !txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let s = double(row["start"]) ?? 0
                        let e = double(row["end"]) ?? (s + 2.0)
                        cues.append(VoiceoverCue(start: s, end: e, text: txt, speaker: row["speaker"] as? String, style: row["style"] as? String))
                    }
                }
            } else if let srt = args["srt_text"] as? String, !srt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                cues = SubtitleParser.parse(srt)
            } else {
                cues = SubtitleVoiceoverEngine.extractCues(from: p0, media: model.media)
            }
            guard !cues.isEmpty else {
                throw MCPToolError("No subtitle cues found. Pass cues, srt_text, or transcribe speech on the timeline first.")
            }

            let syncMode = (args["sync_mode"] as? String).flatMap(VoiceoverSyncMode.init(rawValue:)) ?? .strictSync
            let backend = (args["backend"] as? String).flatMap(VoiceoverTTSBackend.init(rawValue:)) ?? prefs.ttsBackend
            let voice = (args["voice"] as? String) ?? prefs.ttsVoice
            let autoDuck = (args["auto_duck_bgm"] as? Bool) ?? true

            let req = VoiceoverRequest(
                cues: cues,
                syncMode: syncMode,
                backend: backend,
                voice: voice,
                style: args["style"] as? String,
                geminiModel: prefs.geminiTTSModel,
                geminiVoice: voice.isEmpty ? prefs.geminiTTSVoice : voice,
                localTTSBaseURL: prefs.localTTSBaseURL,
                localTTSModel: prefs.localTTSModel,
                autoDuckBGM: autoDuck,
                projectFileURL: model.fileURL,
                projectID: nil
            )
            let placeholder = model.beginGenerativePlaceholder()
            defer { model.finishGenerativePlaceholder(placeholder) }
            let result = try await SubtitleVoiceoverEngine.shared.generate(request: req)
            let placed = try await SubtitleVoiceoverEngine.placeOnTimeline(
                result: result,
                into: model,
                draft: draft,
                autoDuckBGM: autoDuck
            )
            return json([
                "asset_id": placed.asset.id.uuidString,
                "clip_id": placed.clipID.uuidString,
                "track": placed.trackName,
                "path": result.localURL.path,
                "duration_sec": round3(result.durationSec),
                "lufs": round3(result.measuredLUFS),
                "sync_mode": result.syncMode.rawValue,
                "backend": result.backend.rawValue,
                "cue_count": result.cueTimings.count,
                "registry_asset_id": result.registryAssetID ?? NSNull(),
                "revision": Int(model.revision),
            ])

        case "generate_bgm":
            guard let prompt = args["prompt"] as? String, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPToolError("prompt is required.")
            }
            let p0 = draft?.project ?? model.project
            let backend = (args["backend"] as? String).flatMap(BGMGenerationBackend.init(rawValue:)) ?? prefs.bgmBackend
            let dur = double(args["duration_sec"]) ?? max(15.0, p0.duration)
            let bpm = double(args["bpm"]) ?? 120.0
            let req = BGMGenerationRequest(
                prompt: prompt,
                lyrics: (args["lyrics"] as? String) ?? "[inst]",
                durationSec: dur,
                bpm: bpm,
                mood: (args["mood"] as? String) ?? "",
                backend: backend,
                autoDuck: (args["auto_duck_bgm"] as? Bool) ?? true,
                beatSync: (args["beat_sync"] as? Bool) ?? false,
                projectFileURL: model.fileURL,
                projectID: nil
            )
            let placeholder = model.beginGenerativePlaceholder()
            defer { model.finishGenerativePlaceholder(placeholder) }
            let res = try await ACEStepAudioProvider.shared.generate(request: req)
            let placed = try await placeGeneratedAudioAsset(
                res.localURL,
                startTime: max(0, double(args["start_time"]) ?? 0),
                gainDB: -8.0,
                autoDuckUnderDialogue: req.autoDuck,
                duckDB: -14.0,
                beatSyncBPM: req.beatSync ? res.bpm : nil,
                label: "Add Generated BGM",
                model: model,
                who: who,
                draft: draft
            )
            return json([
                "asset_id": placed.asset.id.uuidString,
                "clip_id": placed.clipID.uuidString,
                "track": placed.trackName,
                "path": res.localURL.path,
                "duration_sec": round3(res.durationSec),
                "bpm": round3(res.bpm),
                "backend": res.backend.rawValue,
                "license": res.license,
                "registry_asset_id": res.registryAssetID ?? NSNull(),
                "revision": Int(model.revision),
            ])

        case "generate_sfx":
            guard let prompt = args["prompt"] as? String, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPToolError("prompt is required.")
            }
            let req = SFXGenerationRequest(
                prompt: prompt,
                durationSec: double(args["duration_sec"]) ?? 2.5,
                tags: (args["tags"] as? [String]) ?? [],
                projectFileURL: model.fileURL,
                projectID: nil
            )
            let placeholder = model.beginGenerativePlaceholder()
            defer { model.finishGenerativePlaceholder(placeholder) }
            let res = try await StableAudioOpenProvider.shared.generate(request: req)
            let placed = try await placeGeneratedAudioAsset(
                res.localURL,
                startTime: max(0, double(args["align_time"]) ?? model.playhead),
                gainDB: double(args["gain_db"]) ?? -6.0,
                autoDuckUnderDialogue: false,
                duckDB: -14.0,
                beatSyncBPM: nil,
                label: "Add Generated SFX",
                model: model,
                who: who,
                draft: draft
            )
            return json([
                "asset_id": placed.asset.id.uuidString,
                "clip_id": placed.clipID.uuidString,
                "track": placed.trackName,
                "path": res.localURL.path,
                "duration_sec": round3(res.durationSec),
                "tags": res.tags,
                "license_notice": res.licenseNotice,
                "registry_asset_id": res.registryAssetID ?? NSNull(),
                "revision": Int(model.revision),
            ])

        default:
            return nil
        }
    }

    private static func placeGeneratedAudioAsset(
        _ fileURL: URL,
        startTime: Double,
        gainDB: Double,
        autoDuckUnderDialogue: Bool,
        duckDB: Double,
        beatSyncBPM: Double?,
        label: String,
        model: EditorModel,
        who: String,
        draft: MCPDraft?
    ) async throws -> (asset: MediaAsset, clipID: UUID, trackName: String) {
        let asset = try await importExternalMediaFile(fileURL, into: model, draft: draft)
        let dur = max(0.1, asset.duration)
        let p0 = draft?.project ?? model.project
        var beatPlacements: [BeatPlacement] = []
        if let bpm = beatSyncBPM {
            let v1Clips = p0.videoTracks.first.map { v1 in p0.clips.filter { $0.trackID == v1.id && $0.kind != .audio }.sorted { $0.start < $1.start } } ?? []
            if !v1Clips.isEmpty,
               let grid = await BeatSyncEngine.computeBeatGrid(musicURL: fileURL, musicTimelineStart: startTime, maxDuration: max(30, p0.duration + 10), explicitBPM: bpm),
               let plan = try? BeatSyncEngine.planBeatCuts(clipIDs: v1Clips.map(\.id), project: p0, grid: grid, beatsPerCut: 2) {
                beatPlacements = plan
            }
        }

        var placedID = UUID()
        var trackNameLabel = "A1"
        try await perform([.change(nil, label) { proj in
            let targetTrack: UUID = {
                if let free = proj.freeTrack(.audio, start: startTime, duration: dur) {
                    return free
                }
                return proj.addTrack(.audio)
            }()
            var clip = Clip(trackID: targetTrack, kind: .audio, assetID: asset.id, start: startTime, duration: dur)
            clip.gainDB = min(6.0, max(-36.0, gainDB))
            clip.fadeIn = min(0.015, dur * 0.2)
            clip.fadeOut = min(0.04, dur * 0.25)
            clip.fadeInCurve = .smooth
            clip.fadeOutCurve = .smooth
            proj.clips.append(clip)
            proj.resolveOverlaps(keeping: [clip.id])
            if autoDuckUnderDialogue,
               let voiceTrack = proj.audioTracks.first(where: { $0.id != targetTrack && !$0.locked }) {
                proj.updateTrack(targetTrack) { t in
                    t.duckUnder = voiceTrack.id
                    t.duckDB = duckDB
                }
            }
            if !beatPlacements.isEmpty {
                BeatSyncEngine.apply(beatPlacements, to: &proj)
            }
            placedID = clip.id
            if let ti = proj.trackIndex(targetTrack, kind: .audio) {
                trackNameLabel = "A\(ti + 1)"
            }
        }], model, who, draft)
        return (asset, placedID, trackNameLabel)
    }
}

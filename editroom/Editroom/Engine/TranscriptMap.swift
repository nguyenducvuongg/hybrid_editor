import Foundation

/// One spoken word positioned in both source-media seconds and assembled timeline seconds (`CP-3.1`).
struct TranscriptToken: Identifiable, Equatable, Sendable {
    var id: String { "\(clipID.uuidString):\(wordIndex)" }
    let clipID: UUID
    let assetID: UUID
    let wordIndex: Int
    let text: String
    let sourceStart: Double
    let sourceEnd: Double
    let outputStart: Double
    let outputEnd: Double
    let charRange: NSRange
    let isFiller: Bool
}

/// Bidirectional `SourceTime ↔ OutputTime` transcript projection synced to the timeline.
struct TranscriptDocument: Equatable, Sendable {
    let fullText: String
    let tokens: [TranscriptToken]

    var isEmpty: Bool { tokens.isEmpty }

    /// Finds the token containing (or closest after) a timeline playhead timestamp.
    func token(atOutputTime t: Double) -> TranscriptToken? {
        guard !tokens.isEmpty else { return nil }
        var lo = 0
        var hi = tokens.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let tok = tokens[mid]
            if t < tok.outputStart {
                hi = mid - 1
            } else if t > tok.outputEnd {
                lo = mid + 1
            } else {
                return tok
            }
        }
        return nil
    }

    /// Resolves timeline `outputTime` to `(clipID, sourceTime)`.
    func sourceTime(forOutputTime t: Double, in project: Project? = nil) -> (clipID: UUID, sourceTime: Double)? {
        if let hit = tokens.first(where: { t >= $0.outputStart - 1e-4 && t <= $0.outputEnd + 1e-4 }) {
            let spanOut = max(1e-6, hit.outputEnd - hit.outputStart)
            let frac = ((t - hit.outputStart) / spanOut).clamped(to: 0...1)
            let src = hit.sourceStart + frac * (hit.sourceEnd - hit.sourceStart)
            return (hit.clipID, src)
        }
        if let project,
           let clip = project.clips.first(where: { c in
               t >= c.start - 1e-4 && t <= c.end + 1e-4 && tokens.contains(where: { $0.clipID == c.id })
           }) {
            return (clip.id, clip.sourceTime(at: t))
        }
        return nil
    }

    /// Maps `(clipID, sourceTime)` back into assembled timeline seconds.
    func outputTime(forSourceTime s: Double, clipID: UUID, in project: Project) -> Double? {
        guard let clip = project.clip(clipID) else { return nil }
        let s0 = clip.sourceStart
        let s1 = clip.sourceStart + clip.sourceLength
        guard s >= s0 - 1e-4, s <= s1 + 1e-4 else { return nil }
        return clip.start + clip.timelineSpan(from: s0, to: s.clamped(to: s0...s1))
    }

    /// Returns tokens overlapping an `NSTextView` selection range, or whole word around an insertion cursor.
    func tokens(inCharacterRange range: NSRange) -> [TranscriptToken] {
        guard !tokens.isEmpty else { return [] }
        if range.length == 0 {
            let loc = range.location
            if let hit = tokens.first(where: { loc >= $0.charRange.location && loc <= NSMaxRange($0.charRange) }) {
                return [hit]
            }
            return []
        }
        let end = NSMaxRange(range)
        return tokens.filter { tok in
            let tEnd = NSMaxRange(tok.charRange)
            return tok.charRange.location < end && tEnd > range.location
        }
    }

    func fillerTokens() -> [TranscriptToken] {
        tokens.filter(\.isFiller)
    }

    /// Merges adjacent selected tokens into sorted output timeline delete ranges.
    static func mergedOutputRanges(from selected: [TranscriptToken], mergeGapSec: Double = 0.04) -> [(start: Double, end: Double)] {
        let sorted = selected.sorted { $0.outputStart < $1.outputStart }
        var out: [(start: Double, end: Double)] = []
        for tok in sorted where tok.outputEnd > tok.outputStart + 1e-4 {
            if let last = out.last, tok.outputStart <= last.end + mergeGapSec {
                out[out.count - 1].end = max(last.end, tok.outputEnd)
            } else {
                out.append((tok.outputStart, tok.outputEnd))
            }
        }
        return out
    }
}

/// Builds word-synchronized `TranscriptDocument` projections and performs synced A-roll/B-roll ripple edits (`CP-3.1`).
enum TranscriptMap {
    static let fillerLexicon: Set<String> = [
        "ờ", "ừm", "ừ", "à", "ờm", "ậm", "kiểu", "uh", "um", "er", "ah", "erm", "hmm",
    ]
    private static let fillerPhrases: Set<String> = [
        "thì là", "kiểu như", "you know",
    ]

    private static func normalizeWord(_ word: String) -> String {
        word
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .lowercased(with: Locale(identifier: "vi_VN"))
    }

    static func isFillerWord(_ word: String, previousWord: String? = nil) -> Bool {
        let norm = normalizeWord(word)
        guard !norm.isEmpty else { return false }
        if fillerLexicon.contains(norm) { return true }
        if let prev = previousWord {
            let prevNorm = normalizeWord(prev)
            if !prevNorm.isEmpty, fillerPhrases.contains("\(prevNorm) \(norm)") {
                return true
            }
        }
        return false
    }

    /// Projects spoken words onto the current timeline with bidirectional `SourceTime ↔ OutputTime` mapping.
    @MainActor
    static func build(project: Project, media: MediaStore) -> TranscriptDocument {
        func primaryTrackClips() -> [Clip] {
            if let v1 = project.videoTracks.first {
                let vClips = project.clips
                    .filter { $0.trackID == v1.id && $0.playsSource && $0.assetID != nil }
                    .sorted { $0.start < $1.start }
                if vClips.contains(where: { media.transcript($0.assetID!)?.isEmpty == false }) {
                    return vClips
                }
            }
            if let a1 = project.audioTracks.first {
                return project.clips
                    .filter { $0.trackID == a1.id && $0.playsSource && $0.assetID != nil }
                    .sorted { $0.start < $1.start }
            }
            return []
        }

        let orderedClips = primaryTrackClips()
        guard !orderedClips.isEmpty else {
            return TranscriptDocument(fullText: "", tokens: [])
        }

        var buffer = ""
        var utf16Len = 0
        var tokens: [TranscriptToken] = []

        for clip in orderedClips {
            guard let directAssetID = clip.assetID else { continue }
            let partnerAssetID: UUID? = {
                if media.transcript(directAssetID)?.words.isEmpty == false { return directAssetID }
                let linkedIDs = project.linked([clip.id])
                return project.clips
                    .first { $0.id != clip.id && linkedIDs.contains($0.id) && $0.assetID != nil && media.transcript($0.assetID!)?.words.isEmpty == false }?
                    .assetID
            }()
            guard let assetID = partnerAssetID,
                  let transcript = media.transcript(assetID),
                  !transcript.words.isEmpty else { continue }

            let sStart = clip.sourceStart
            let sEnd = clip.sourceStart + clip.sourceLength
            var prevWord: String?

            for (idx, word) in transcript.words.enumerated() {
                guard word.end > sStart + 1e-4, word.start < sEnd - 1e-4 else {
                    prevWord = word.text
                    continue
                }
                let clampedS0 = max(sStart, word.start)
                let clampedS1 = min(sEnd, word.end)
                guard clampedS1 > clampedS0 + 1e-4 else {
                    prevWord = word.text
                    continue
                }

                let out0 = clip.start + clip.timelineSpan(from: sStart, to: clampedS0)
                let out1 = clip.start + clip.timelineSpan(from: sStart, to: clampedS1)
                guard out1 > out0 + 1e-4 else {
                    prevWord = word.text
                    continue
                }

                let clean = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else {
                    prevWord = word.text
                    continue
                }

                if !buffer.isEmpty {
                    buffer.append(" ")
                    utf16Len += 1
                }
                let len = clean.utf16.count
                let charRange = NSRange(location: utf16Len, length: len)
                buffer.append(clean)
                utf16Len += len

                tokens.append(TranscriptToken(
                    clipID: clip.id,
                    assetID: assetID,
                    wordIndex: idx,
                    text: clean,
                    sourceStart: clampedS0,
                    sourceEnd: clampedS1,
                    outputStart: out0,
                    outputEnd: out1,
                    charRange: charRange,
                    isFiller: isFillerWord(clean, previousWord: prevWord)
                ))
                prevWord = clean
            }
        }

        return TranscriptDocument(fullText: buffer, tokens: tokens)
    }

    /// Synchronously ripple-deletes timeline output ranges across V1, linked A1, and synced V2+ overlays,
    /// applying a smooth micro-crossfade (`10–15ms`) on newly exposed audio seams to prevent clicks.
    static func rippleDelete(
        outputRanges: [(start: Double, end: Double)],
        in sourceProject: Project,
        tracks explicitTracks: Set<UUID>? = nil,
        microCrossfadeSec: Double = 0.012
    ) -> Project {
        let clampedFade = min(0.015, max(0.010, microCrossfadeSec))
        let merged = mergeDescending(outputRanges)
        guard !merged.isEmpty else { return sourceProject }

        var project = sourceProject
        let defaultTracks = Set(
            project.videoTracks.filter { !$0.locked }.map(\.id)
            + project.audioTracks.filter { !$0.locked && $0.duckUnder == nil }.map(\.id)
        )
        let targetTracks = (explicitTracks ?? defaultTracks).filter { !project.isLocked($0) }
        guard !targetTracks.isEmpty else { return project }

        for range in merged where range.end > range.start + 1e-4 {
            let cutAt = range.start
            project.rippleRemove(from: range.start, to: range.end, tracks: targetTracks)
            applyMicroCrossfade(around: cutAt, in: &project, tracks: targetTracks, duration: clampedFade)
        }
        project.sanitize()
        return project
    }

    /// Applies transcript-driven ripple deletion inside a single atomic `EditorModel` Undo step (`I1`).
    @MainActor
    @discardableResult
    static func applyRippleDelete(
        outputRanges: [(start: Double, end: Double)],
        model: EditorModel,
        microCrossfadeSec: Double = 0.012
    ) -> Int {
        let merged = mergeDescending(outputRanges)
        guard !merged.isEmpty else { return 0 }
        let before = model.project
        model.mutate { proj in
            proj = rippleDelete(outputRanges: merged, in: proj, microCrossfadeSec: microCrossfadeSec)
        }
        return before != model.project ? merged.count : 0
    }

    private static func mergeDescending(_ raw: [(start: Double, end: Double)]) -> [(start: Double, end: Double)] {
        let sorted = raw
            .map { (start: max(0, $0.start), end: max(0, $0.end)) }
            .filter { $0.end > $0.start + 1e-4 }
            .sorted { $0.start < $1.start }
        var ascending: [(start: Double, end: Double)] = []
        for r in sorted {
            if let last = ascending.last, r.start <= last.end + 1e-4 {
                ascending[ascending.count - 1].end = max(last.end, r.end)
            } else {
                ascending.append(r)
            }
        }
        return ascending.reversed()
    }

    private static func applyMicroCrossfade(
        around seam: Double,
        in project: inout Project,
        tracks: Set<UUID>,
        duration: Double
    ) {
        let tol = max(0.02, 1.0 / max(1.0, project.fps))
        for i in project.clips.indices {
            let c = project.clips[i]
            guard c.kind == .audio, tracks.contains(c.trackID), !c.clipLocked else { continue }
            let cap = min(duration, c.duration * 0.4)
            guard cap > 1e-4 else { continue }
            if abs(c.end - seam) <= tol {
                project.clips[i].fadeOut = max(c.fadeOut, cap)
                project.clips[i].fadeOutCurve = .smooth
            }
            if abs(c.start - seam) <= tol {
                project.clips[i].fadeIn = max(c.fadeIn, cap)
                project.clips[i].fadeInCurve = .smooth
            }
        }
    }
}

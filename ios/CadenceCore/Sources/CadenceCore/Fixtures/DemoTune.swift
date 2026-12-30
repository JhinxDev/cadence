import Foundation

/// The demo's music: a short piece written by code for each song, so that the demo can be heard
/// without a server and without anybody else's recordings. The same id always gives the same piece.
enum DemoTune {
    static let rate = 22_050
    private static let headerSize = 44

    /// A 16-bit mono WAV that lasts as long as the song.
    static func wav(id: String, seconds: Int) -> Data {
        let total = max(2, seconds) * rate
        var composer = Composer(id: id)
        let (calm, full) = composer.compose()

        var data = Data(capacity: headerSize + total * 2)
        data.append(header(samples: total))
        // Starts without drums, then every third round is without them again.
        var written = 0
        var round = 0
        while written < total {
            let loop = round.isMultiple(of: 3) ? calm : full
            let count = min(loop.count, total - written)
            loop.withUnsafeBytes { data.append(contentsOf: $0.prefix(count * 2)) }
            written += count
            round += 1
        }
        fade(&data, samples: total, over: rate / 50, atEnd: false)
        fade(&data, samples: total, over: min(total / 4, rate * 4), atEnd: true)
        return data
    }

    private static func header(samples: Int) -> Data {
        var data = Data("RIFF".utf8)
        data.append(little: UInt32(36 + samples * 2))
        data.append(Data("WAVEfmt ".utf8))
        data.append(little: UInt32(16))
        data.append(little: UInt16(1))
        data.append(little: UInt16(1))
        data.append(little: UInt32(rate))
        data.append(little: UInt32(rate * 2))
        data.append(little: UInt16(2))
        data.append(little: UInt16(16))
        data.append(Data("data".utf8))
        data.append(little: UInt32(samples * 2))
        return data
    }

    private static func fade(_ data: inout Data, samples: Int, over length: Int, atEnd: Bool) {
        guard length > 0 else { return }
        data.withUnsafeMutableBytes { bytes in
            let first = atEnd ? samples - length : 0
            for step in 0..<length {
                let offset = headerSize + (first + step) * 2
                let level = Float(atEnd ? length - 1 - step : step) / Float(length)
                let sample = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self))
                bytes.storeBytes(of: Int16(Float(sample) * level).littleEndian, toByteOffset: offset, as: Int16.self)
            }
        }
    }
}

/// Writes eight bars: soft chords, a bass, a small melody and a quiet beat.
private struct Composer {
    private static let beats = 32
    private static let major = [0, 2, 4, 5, 7, 9, 11]
    private static let pentatonic = [0, 2, 4, 7, 9]
    /// Steps of the scale the four chords stand on. Each is played for one bar, twice.
    private static let progressions = [
        [0, 4, 5, 3], [5, 3, 0, 4], [0, 5, 3, 4], [1, 4, 0, 5], [0, 2, 3, 4], [3, 4, 2, 5], [5, 1, 4, 0],
    ]
    private static let strums: [[Double]] = [[0, 2.5], [0, 1.5, 3], [0, 2], [0, 1.5, 2.5]]
    /// One turn of a sine, read at different speeds for different notes.
    private static let sine: [Float] = (0..<2048).map { Float(sin(Double($0) / 2048 * 2 * .pi)) }

    private struct Voice {
        /// How loud the second and third partial are, next to the first.
        var partials: [Float]
        /// The time in which a note falls to about a third.
        var decay: Double
        var level: Float
    }

    private static let keys = Voice(partials: [1, 0.32, 0.1], decay: 0.95, level: 0.2)
    private static let bass = Voice(partials: [1, 0.18], decay: 0.6, level: 0.42)
    private static let lead = Voice(partials: [1, 0.12, 0.2], decay: 0.5, level: 0.24)

    private var random: SeededRandom
    private let samplesPerBeat: Double
    private let root: Int
    private var mix: [Float]

    init(id: String) {
        random = SeededRandom(id)
        let tempo = 74 + random.next(below: 38)
        samplesPerBeat = Double(DemoTune.rate) * 60 / Double(tempo)
        root = 45 + random.next(below: 10)
        mix = [Float](repeating: 0, count: Int(samplesPerBeat * Double(Self.beats)))
    }

    /// The same eight bars without and with drums.
    mutating func compose() -> (calm: [Int16], full: [Int16]) {
        let chords = random.pick(Self.progressions)
        addChords(chords)
        addBass(chords)
        addMelody(chords)
        let calm = mix
        addDrums()
        // One level for both, or the drums would make everything else quieter.
        let peak = mix.reduce(Float(0.001)) { max($0, abs($1)) }
        let gain = 0.62 * Float(Int16.max) / peak
        let limit = Float(Int16.max)
        func samples(_ mix: [Float]) -> [Int16] {
            mix.map { Int16(max(-limit, min(limit, $0 * gain))).littleEndian }
        }
        return (samples(calm), samples(mix))
    }

    private mutating func addChords(_ chords: [Int]) {
        let strum = random.pick(Self.strums)
        for bar in 0..<8 {
            let step = chords[bar % 4]
            for (index, beat) in strum.enumerated() {
                for third in 0..<4 {
                    var note = root + 12 + Self.scaleNote(step + third * 2)
                    while note > 72 { note -= 12 }
                    // A little later for each note, as a hand would play it.
                    let start = Double(bar * 4) + beat + Double(third) * 0.02
                    add(note, at: start, beats: 2.4, Self.keys, loudness: index == 0 ? 1 : 0.7)
                }
            }
        }
    }

    private mutating func addBass(_ chords: [Int]) {
        for bar in 0..<8 {
            var note = root + Self.scaleNote(chords[bar % 4])
            while note > 47 { note -= 12 }
            let start = Double(bar * 4)
            add(note, at: start, beats: 1.6, Self.bass)
            add(note, at: start + 2, beats: 1.2, Self.bass, loudness: 0.8)
            if random.chance(0.5) { add(note + 7, at: start + 3.5, beats: 0.5, Self.bass, loudness: 0.6) }
        }
    }

    /// Two bars that come back, each time with another ending, and room to breathe.
    private mutating func addMelody(_ chords: [Int]) {
        var place = 5 + random.next(below: 3)
        var phrase: [(beat: Double, place: Int)] = []
        for eighth in 0..<14 where random.chance(eighth.isMultiple(of: 2) ? 0.62 : 0.3) {
            place = min(11, max(3, place + random.next(below: 5) - 2))
            phrase.append((Double(eighth) / 2, place))
        }
        for turn in 0..<4 {
            for (index, tone) in phrase.enumerated() {
                let isLast = index == phrase.count - 1
                let place = isLast ? [5, 7, 4, 5][turn] : tone.place
                // Every other time a few notes are left out.
                if !isLast, !turn.isMultiple(of: 2), random.chance(0.25) { continue }
                let note = root + 12 + Self.pentatonic[place % 5] + 12 * (place / 5)
                add(note, at: Double(turn * 8) + tone.beat, beats: isLast ? 2 : 0.9, Self.lead)
            }
        }
    }

    private mutating func addDrums() {
        for bar in 0..<8 {
            let start = Double(bar * 4)
            for beat in [0.0, 2.5] { addKick(at: start + beat) }
            for beat in [1.0, 3.0] { addNoise(at: start + beat, seconds: 0.12, level: 0.09) }
            for eighth in 0..<8 { addNoise(at: start + Double(eighth) / 2, seconds: 0.03, level: 0.035) }
        }
    }

    private static func scaleNote(_ step: Int) -> Int {
        major[step % 7] + 12 * (step / 7)
    }

    // MARK: - Sound

    private mutating func add(_ note: Int, at beat: Double, beats: Double, _ voice: Voice, loudness: Float = 1) {
        let frequency = 440 * pow(2, Double(note - 69) / 12)
        let count = Int(beats * samplesPerBeat)
        let start = Int(beat * samplesPerBeat)
        let attack = Float(DemoTune.rate) * 0.006
        let release = min(count / 2, DemoTune.rate / 12)
        for (partial, share) in voice.partials.enumerated() {
            // High partials fade sooner, which makes the tone round.
            let fall = Float(exp(-1 / (voice.decay / Double(partial + 1) * Double(DemoTune.rate))))
            let turn = UInt32(frequency * Double(partial + 1) / Double(DemoTune.rate) * 4_294_967_296)
            let peak = voice.level * share * loudness
            Self.sine.withUnsafeBufferPointer { sine in
                mix.withUnsafeMutableBufferPointer { mix in
                    var phase: UInt32 = 0
                    var level = peak
                    var position = start % mix.count
                    for index in 0..<count {
                        var sample = sine[Int(phase >> 21)] * level
                        if Float(index) < attack { sample *= Float(index) / attack }
                        if count - index < release { sample *= Float(count - index) / Float(release) }
                        mix[position] += sample
                        phase &+= turn
                        level *= fall
                        // What rings on at the end belongs to the start of the next round.
                        position += 1
                        if position == mix.count { position = 0 }
                    }
                }
            }
        }
    }

    private mutating func addKick(at beat: Double) {
        let count = DemoTune.rate / 5
        let start = Int(beat * samplesPerBeat)
        var phase = 0.0
        for index in 0..<count {
            let progress = Double(index) / Double(count)
            phase += (48 + 70 * exp(-progress * 14)) / Double(DemoTune.rate)
            let level = 0.42 * exp(-progress * 5) * (1 - progress)
            mix[(start + index) % mix.count] += Float(sin(phase * 2 * .pi) * level)
        }
    }

    private mutating func addNoise(at beat: Double, seconds: Double, level: Float) {
        let count = Int(seconds * Double(DemoTune.rate))
        let start = Int(beat * samplesPerBeat)
        var last: Float = 0
        for index in 0..<count {
            let value = Float(random.next(below: 2001)) / 1000 - 1
            let fall = 1 - Float(index) / Float(count)
            mix[(start + index) % mix.count] += (value - last) * 0.5 * level * fall * fall
            last = value
        }
    }
}

/// The same numbers for the same text, on every device.
private struct SeededRandom {
    private var state: UInt64 = 1_469_598_103_934_665_603

    init(_ text: String) {
        for byte in text.utf8 { state = (state ^ UInt64(byte)) &* 1_099_511_628_211 }
    }

    mutating func next(below limit: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((value ^ (value >> 31)) % UInt64(limit))
    }

    mutating func chance(_ share: Double) -> Bool { next(below: 1000) < Int(share * 1000) }

    mutating func pick<Item>(_ items: [Item]) -> Item { items[next(below: items.count)] }
}

/// The demo's songs as files, because the system's player can't ask `DemoServer` for them.
final class DemoSongs: Sendable {
    private static let limit = 10
    private let directory: URL

    init(directory: URL? = nil) {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        self.directory = directory
            ?? (caches ?? FileManager.default.temporaryDirectory).appendingPathComponent("CadenceDemoSongs")
    }

    private func address(_ track: Track) -> URL {
        let name = String(track.id.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        return directory.appendingPathComponent("\(name).wav")
    }

    func file(for track: Track) -> URL? {
        let url = address(track)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Writes the song's file, away from the main thread. Nil when it can't be stored.
    func make(_ track: Track) async -> URL? {
        if let known = file(for: track) { return known }
        let url = address(track)
        let directory = self.directory
        return await Task.detached(priority: .userInitiated) { () -> URL? in
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                Self.trim(directory)
                try DemoTune.wav(id: track.id, seconds: track.durationSec).write(to: url, options: .atomic)
                return url
            } catch {
                return nil
            }
        }.value
    }

    func removeAll() {
        let directory = self.directory
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: directory) }
    }

    private static func trim(_ directory: URL) {
        let key = URLResourceKey.contentModificationDateKey
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [key])) ?? []
        guard files.count >= limit else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast) }
        for (file, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(limit - 1) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

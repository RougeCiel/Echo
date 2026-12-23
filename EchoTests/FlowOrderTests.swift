import XCTest
@testable import EchoKit

final class FlowOrderTests: XCTestCase {
    private func item(_ id: String, artist: String? = nil, bpm: Double? = nil, trust: Double = 0.9, energy: Double = 0.5) -> FlowItem {
        FlowItem(id: id, artist: artist ?? "a-\(id)", bpm: bpm, tempoTrust: trust, energy: energy)
    }

    private func ordered(_ items: [FlowItem], _ shape: FlowShape = .wave, opening: String? = nil) -> [FlowItem] {
        FlowOrder.order(items, shape: shape, opening: opening).map { items[$0] }
    }

    func testTempoGapFoldsDoubleAndHalfTime() {
        XCTAssertEqual(FlowOrder.tempoGap(120, 126), FlowOrder.tempoGap(126, 120), accuracy: 1e-12)
        XCTAssertEqual(FlowOrder.tempoGap(120, 126), log2(1.05), accuracy: 1e-12)
        XCTAssertLessThan(FlowOrder.tempoGap(70, 140), 0.02, "half time is near")
        XCTAssertLessThan(FlowOrder.tempoGap(174, 86), 0.04)
        XCTAssertGreaterThan(FlowOrder.tempoGap(100, 150), 0.4)
        XCTAssertEqual(FlowOrder.tempoGap(0, 120), .infinity)
    }

    func testTempoCostWeighsTrust() {
        let close = FlowOrder.tempoCost((128, 1), (129, 1))
        let far = FlowOrder.tempoCost((128, 1), (100, 1))
        let unknown = FlowOrder.tempoCost((128, 1), (nil, 0))
        XCTAssertLessThan(close, 0.2)
        XCTAssertGreaterThan(far, 1)
        XCTAssertLessThan(close, unknown)
        XCTAssertLessThan(unknown, far)
        // Little trusted, a far tempo costs little more than an unknown one.
        XCTAssertLessThan(FlowOrder.tempoCost((128, 0.2), (100, 0.2)), unknown + 0.1)
    }

    func testPermutationWhateverTheInputOrder() {
        XCTAssertEqual(FlowOrder.order([], shape: .wave), [])
        XCTAssertEqual(FlowOrder.order([item("x")], shape: .wave), [0])
        var generator = SeededGenerator(seed: 7)
        let items = (0..<40).map { i in
            item("t\(i)", artist: "a\(i % 9)", bpm: i % 5 == 0 ? nil : Double.random(in: 80...170, using: &generator),
                 energy: Double.random(in: 0...1, using: &generator))
        }
        let first = ordered(items).map(\.id)
        XCTAssertEqual(Set(first), Set(items.map(\.id)))
        XCTAssertEqual(first.count, items.count)
        for _ in 0..<3 {
            XCTAssertEqual(ordered(items.shuffled(using: &generator)).map(\.id), first, "the same order whatever the input's")
        }
        // Duplicates (a playlist may hold a track twice) are all kept.
        let twice = FlowOrder.order(items + [items[3]], shape: .wave)
        XCTAssertEqual(twice.sorted(), Array(0...items.count))
    }

    func testTwoTempoGroupsCrossOnce() {
        var generator = SeededGenerator(seed: 3)
        let slow = (0..<12).map { item("s\($0)", bpm: 90 + Double.random(in: -3...3, using: &generator)) }
        let fast = (0..<12).map { item("f\($0)", bpm: 128 + Double.random(in: -3...3, using: &generator)) }
        let out = ordered((slow + fast).shuffled(using: &generator), .steady)
        let groups = out.map { $0.id.first! }
        let crossings = zip(groups, groups.dropFirst()).filter { $0 != $1 }.count
        XCTAssertEqual(crossings, 1, String(groups))
    }

    func testHalfTimeIsANeighbour() {
        let items = [item("a", bpm: 70), item("b", bpm: 100), item("c", bpm: 141), item("d", bpm: 102), item("e", bpm: 99)]
        let out = ordered(items, .steady).map(\.id)
        let (a, c) = (out.firstIndex(of: "a")!, out.firstIndex(of: "c")!)
        XCTAssertEqual(abs(a - c), 1, "\(out)")
    }

    func testWaveHasNoJumpAndPeaksLate() {
        let items = (0..<30).map { item(String(format: "e%02d", 29 - $0), energy: Double($0) / 29) }
        let out = ordered(items, .wave)
        let energies = out.map(\.energy)
        for (x, y) in zip(energies, energies.dropFirst()) { XCTAssertLessThanOrEqual(abs(x - y), 0.2, "\(energies)") }
        let peak = energies.firstIndex(of: energies.max()!)!
        XCTAssertGreaterThanOrEqual(peak, 15, "\(energies)")
        XCTAssertLessThan(energies.prefix(5).reduce(0, +), energies[15..<20].reduce(0, +))
    }

    func testUnknownTemposFollowTheEnergyCurve() {
        var generator = SeededGenerator(seed: 11)
        let items = (0..<40).map { item("u\($0)", energy: Double.random(in: 0...1, using: &generator)) }
        let energies = ordered(items, .wave).map(\.energy)
        func mean(_ s: ArraySlice<Double>) -> Double { s.reduce(0, +) / Double(s.count) }
        XCTAssertLessThan(mean(energies.prefix(10)), mean(energies[22..<32]), "\(energies)")
        XCTAssertLessThan(mean(energies.suffix(4)), mean(energies[24..<30]) + 0.05, "it eases off at the end")
    }

    func testOpeningAndArtistSpacing() {
        // Three artists, four tracks each, all alike: never twice within 3.
        let items = (0..<12).map { item("t\($0)", artist: "a\($0 % 3)", bpm: 120) }
        let out = ordered(items, .steady, opening: "t7")
        XCTAssertEqual(out.first?.id, "t7")
        for k in 1..<out.count {
            XCTAssertNotEqual(out[k].artist, out[k - 1].artist)
            if k > 1 { XCTAssertNotEqual(out[k].artist, out[k - 2].artist, "\(out.map(\.artist))") }
        }
        // An opening that is not there is ignored.
        XCTAssertEqual(ordered(items, .steady, opening: "nope").count, 12)
    }

    func testTracksBecomeItems() {
        let tracks = [Track(id: "1", title: "Lullaby", artists: [ArtistRef(id: "x", name: "X")]),
                      Track(id: "2", title: "Banger", artists: [ArtistRef(id: "y", name: "Y")])]
        let loud = TrackSound(bpm: 128, pulse: 0.8, loudnessDB: -8, bassDB: -6, onsetRate: 6)
        let items = FlowOrder.items(tracks, tempos: ["2": TrackTempo(deezerBPM: 127, sound: loud)],
                                    library: UserLibrary(), settings: TasteSettings())
        XCTAssertNil(items[0].bpm)
        XCTAssertEqual(items[1].bpm, 128)
        XCTAssertEqual(items[1].tempoTrust, 0.9)
        XCTAssertGreaterThan(items[1].energy, items[0].energy, "measured loud, against a calm title")
        XCTAssertEqual(items[1].artist, "y")

        // 1000 tracks stay quick enough to order on a tap.
        var generator = SeededGenerator(seed: 5)
        let many = (0..<1000).map { i in
            item("m\(i)", artist: "a\(i % 60)", bpm: Double.random(in: 80...170, using: &generator), energy: Double.random(in: 0...1, using: &generator))
        }
        let started = Date()
        XCTAssertEqual(FlowOrder.order(many, shape: .wave).count, 1000)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }
}


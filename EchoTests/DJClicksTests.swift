import Accelerate
import XCTest
@testable import EchoKit

/// What the last check of a transition must hear, and the samples all of it is made of.
final class DJClicksTests: XCTestCase {
    func testClicksAndHalfBeatsAreHeard() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dj-clicks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let pair = try DJFixture.pair(in: directory), request = DJRequest(outgoing: pair.outgoing.url, incoming: pair.incoming.url, earliestExit: 0, seed: 2)
        for recipe in [DJRecipe.bassSwap, .rollSlam] {
            let plan = try XCTUnwrap(DJPlanner.plans(from: pair.outgoing.track, to: pair.incoming.track, request: request, only: recipe).first)
            let take = try DJRenderer.mix(plan, request: request, outgoing: DJReader(request.outgoing), incoming: DJReader(request.incoming)).0
            XCTAssertEqual(DJClicks.faults(take), [], recipe.rawValue)
            XCTAssertFalse(take.edits.isEmpty)

            // A millisecond of nothing.
            var hole = take
            let beat = Int(take.clock.beat), at = take.drop + 2 * beat + beat / 10
            for c in 0..<2 { for i in 0..<22 { hole.mix[c][at + i] = 0 } }
            XCTAssertTrue(DJClicks.faults(hole).contains { $0.hasPrefix("click at beat 2") }, recipe.rawValue)

            // A piece that starts dead on the join of two, in the track itself.
            var cut = take
            let edit = try XCTUnwrap(take.edits.last { $0 > take.drop - 8 * beat && $0 < take.drop }) - Int(take.clock.lead + take.clock.fade / 2)
            for i in edit..<(edit + 300) {
                cut.outgoing[i] += 0.3
                for c in 0..<2 { cut.mix[c][i] += 0.3 }
            }
            XCTAssertTrue(DJClicks.faults(cut).contains { $0.hasPrefix("hard cut") || $0.hasPrefix("click") }, recipe.rawValue)

            var half = take
            half.incoming = DJSamples([Float](repeating: 0, count: beat / 2) + take.incoming.dropLast(beat / 2))
            XCTAssertTrue(DJClicks.faults(half).contains("the incoming is on the off-beat"), recipe.rawValue)
        }
    }

    func testSamplesAreAValue() {
        var a = DJSamples([1, 2, 3]), b = a
        b[0] = 9
        b.append([4, 5] as [Float])
        XCTAssertEqual([Float](a), [1, 2, 3])
        XCTAssertEqual([Float](b), [9, 2, 3, 4, 5])
        a.withUnsafeMutableBufferPointer { $0[1] = 7 }
        XCTAssertEqual([Float](a), [1, 7, 3])
        b.keep(2)
        b.append([6] as [Float])
        XCTAssertEqual([Float](b), [9, 2, 6])
        XCTAssertEqual([Float](DJSamples(b[1...])), [2, 6])
        let c = b
        vDSP.multiply(2, c[1...], result: &b[1...])
        XCTAssertEqual([Float](b), [9, 4, 12])
        XCTAssertEqual([Float](c), [9, 2, 6])
        XCTAssertTrue(DJSamples().isEmpty)
        XCTAssertEqual(vDSP.maximumMagnitude(DJSamples(zeros: 100_000)), 0)
    }

    /// Let go, they leave nothing behind: the heap would keep hundreds of megabytes.
    func testSamplesGoBackToTheSystem() {
        func used() -> Int {
            var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            _ = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
            }
            return Int(info.phys_footprint)
        }
        let before = used()
        for size in 1...12 {
            var held = (0..<4).map { _ in DJSamples(zeros: size * 500_000) }
            for i in held.indices { held[i].withUnsafeMutableBufferPointer { vDSP_vfill([1], $0.baseAddress!, 1, vDSP_Length($0.count)) } }
            XCTAssertEqual(held[3][size * 500_000 - 1], 1)
        }
        XCTAssertLessThan(used() - before, 20_000_000)
    }
}

import XCTest
@testable import OrbDock

final class AttentionRequestsTests: XCTestCase {
    func testACriticalRequestLastsUntilTheAppTakesItBack() {
        var requests = AttentionRequests()
        requests.update(7, wantsAttention: true, at: 100)
        requests.expire(at: 500)
        XCTAssertEqual(requests.apps, [7])
        XCTAssertNil(requests.nextEnd)
        requests.update(7, wantsAttention: false, at: 501)
        XCTAssertTrue(requests.apps.isEmpty)
    }

    func testAnInformationalRequestIsShownLongEnoughToBeSeen() {
        // The app's request is over a moment after it is made.
        var requests = AttentionRequests()
        requests.update(7, wantsAttention: true, at: 100)
        requests.update(7, wantsAttention: false, at: 100.05)
        XCTAssertEqual(requests.apps, [7])
        XCTAssertEqual(try XCTUnwrap(requests.nextEnd), 100 + AttentionRequests.shortest, accuracy: 0.0001)
        requests.expire(at: 100 + AttentionRequests.shortest)
        XCTAssertTrue(requests.apps.isEmpty)
        XCTAssertNil(requests.nextEnd)
    }

    func testAskingAgainKeepsTheRequestGoing() {
        var requests = AttentionRequests()
        requests.update(7, wantsAttention: true, at: 100)
        requests.update(7, wantsAttention: false, at: 100.1)
        requests.update(7, wantsAttention: true, at: 100.2)
        requests.expire(at: 200)
        XCTAssertEqual(requests.apps, [7])
    }

    func testGoingToTheAppAnswersItAtOnce() {
        var requests = AttentionRequests()
        requests.update(7, wantsAttention: true, at: 100)
        requests.update(8, wantsAttention: true, at: 100)
        requests.answer(7)
        XCTAssertEqual(requests.apps, [8])
        requests.update(7, wantsAttention: false, at: 101)
        XCTAssertEqual(requests.apps, [8], "taking back an answered request changes nothing")
    }
}

final class IconMotionTests: XCTestCase {
    func testAttentionHopsTwiceThenRests() {
        let motion = IconMotion.attention
        XCTAssertEqual(motion.lift(at: 0), 0, accuracy: 0.0001)
        XCTAssertEqual(motion.lift(at: 0.275), 0.5, accuracy: 0.001, "top of the big hop")
        XCTAssertEqual(motion.lift(at: 0.725), 0.18, accuracy: 0.001, "top of the small hop")
        XCTAssertEqual(motion.lift(at: 1.2), 0, "resting")
        XCTAssertEqual(motion.lift(at: 1.6 + 0.275), 0.5, accuracy: 0.001, "and again")
    }

    func testStoppingWaitsForTheIconToLand() {
        let attention = IconMotion.attention
        XCTAssertEqual(attention.nextRest(after: 0.3), 0.9, accuracy: 0.0001)
        XCTAssertEqual(attention.nextRest(after: 1.2), 1.2, accuracy: 0.0001, "already resting: stop now")
        XCTAssertEqual(IconMotion.float.nextRest(after: 0.5), 1.2, accuracy: 0.0001)
        XCTAssertEqual(IconMotion.float.lift(at: IconMotion.float.nextRest(after: 0.5)), 0, accuracy: 0.0001)
    }

    func testTheLaunchFloatIsGentle() {
        let peak = stride(from: 0.0, to: 1.2, by: 0.01).map { IconMotion.float.lift(at: $0) }.max() ?? 0
        XCTAssertLessThanOrEqual(peak, 0.08)
        XCTAssertGreaterThan(peak, 0.03)
    }
}

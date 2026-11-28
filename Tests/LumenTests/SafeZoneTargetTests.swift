import Testing
@testable import LumenDirector

@Suite struct SafeZoneTargetTests {
    @Test func movementInsideZoneLeavesTargetUnchanged() {
        let held = SIMD2<Double>(500, 400)
        #expect(SafeZoneTarget.update(held: held, subject: SIMD2(530, 370), halfZone: SIMD2(80, 60)) == held)
    }
    @Test func onlyCrossedAxisMovesByMinimumRequiredDistance() {
        let held = SIMD2<Double>(500, 400)
        let target = SafeZoneTarget.update(held: held, subject: SIMD2(650, 370), halfZone: SIMD2(80, 60))
        #expect(target == SIMD2(570, 400))
        #expect(SafeZoneTarget.update(held: target, subject: SIMD2(630, 380), halfZone: SIMD2(80, 60)) == target)
    }
}

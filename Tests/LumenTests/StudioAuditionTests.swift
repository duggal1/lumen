import Testing
@testable import LumenUI

@Test func studioAuditionVolumeIsBoundedAndIndependent() {
    #expect(StudioAuditionMath.volume(db: 0) == 1)
    #expect(abs(StudioAuditionMath.volume(db: -20) - 0.1) < 0.0001)
    #expect(StudioAuditionMath.volume(db: 12) == 1)
    #expect(StudioAuditionMath.volume(db: .nan) == 0)
    #expect(StudioAuditionMath.volume(db: -48) < StudioAuditionMath.volume(db: -14))
}

@Test func studioAuditionClockDoesNotExtrapolate() {
    #expect(StudioAuditionMath.fraction(time: 3, duration: 12) == 0.25)
    #expect(StudioAuditionMath.fraction(time: -1, duration: 12) == 0)
    #expect(StudioAuditionMath.fraction(time: 20, duration: 12) == 1)
    #expect(StudioAuditionMath.fraction(time: 3, duration: 0) == 0)
    #expect(StudioAuditionMath.fraction(time: .infinity, duration: 12) == 0)
}

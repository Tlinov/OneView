import Darwin

final class CriticalSamplingTimer {
    static let schedulingFlags = UInt32(NOTE_CRITICAL)

    private let descriptor: Int32
    private let identifier: UInt = 1

    init(intervalMilliseconds: UInt32) throws {
        guard intervalMilliseconds > 0 else {
            throw PresentationProcessSamplerError.samplingClock
        }
        let descriptor = kqueue()
        guard descriptor >= 0 else {
            throw PresentationProcessSamplerError.samplingClock
        }
        var registration = kevent(
            ident: identifier,
            filter: Int16(EVFILT_TIMER),
            flags: UInt16(EV_ADD | EV_ENABLE),
            fflags: Self.schedulingFlags,
            data: Int(intervalMilliseconds),
            udata: nil
        )
        guard kevent(descriptor, &registration, 1, nil, 0, nil) == 0 else {
            close(descriptor)
            throw PresentationProcessSamplerError.samplingClock
        }
        self.descriptor = descriptor
    }

    deinit {
        close(descriptor)
    }

    @discardableResult
    func waitForNextTick() throws -> UInt64 {
        var event = kevent()
        guard kevent(descriptor, nil, 0, &event, 1, nil) == 1,
              event.ident == identifier,
              event.filter == Int16(EVFILT_TIMER),
              event.flags & UInt16(EV_ERROR) == 0,
              event.data > 0
        else { throw PresentationProcessSamplerError.samplingClock }
        return UInt64(event.data)
    }
}

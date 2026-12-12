import CoreServices
import Foundation

/// Watch the entire tree because resuming an old conversation appends to its original file.
final class SessionWatcher {
    private final class Handler {
        let receive: @Sendable ([String]) -> Void
        init(_ receive: @escaping @Sendable ([String]) -> Void) { self.receive = receive }
    }

    private let stream: FSEventStreamRef

    init?(root: URL, receive: @escaping @Sendable ([String]) -> Void) {
        let handler = Handler(receive)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(handler).toOpaque(),
            retain: { UnsafeRawPointer(Unmanaged<Handler>.fromOpaque($0!).retain().toOpaque()) },
            release: { Unmanaged<Handler>.fromOpaque($0!).release() }, copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        let created = withExtendedLifetime(handler) {
            FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
                guard let info else { return }
                let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
                let names = paths.assumingMemoryBound(to: UnsafeMutablePointer<CChar>.self)
                var changed: [String] = []
                for index in 0..<count {
                    if flags[index] & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0 {
                        handler.receive([])
                        return
                    }
                    let path = String(cString: names[index])
                    if path.hasSuffix(".jsonl") { changed.append(path) }
                }
                if !changed.isEmpty { handler.receive(changed) }
            }, &context, [root.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4, flags)
        }
        guard let created else { return nil }
        stream = created
        FSEventStreamSetDispatchQueue(created, DispatchQueue(label: "CodexQuotaPet.sessions", qos: .utility))
        guard FSEventStreamStart(created) else { return nil }
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

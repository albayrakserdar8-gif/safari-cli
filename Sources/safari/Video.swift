import AVFoundation
import Foundation
import ScreenCaptureKit
import VideoToolbox

// Only the signal handler writes this flag.
nonisolated(unsafe) var videoStopRequested: sig_atomic_t = 0

enum Video {
    static let maxSeconds: Double = 600
    static var statePath: String { Paths.dir + "/video.json" }
    static var now: Double { ProcessInfo.processInfo.systemUptime }

    // No persisted PID is ever signalled. Each helper listens only to its own mailbox.
    struct State: Codable {
        let key: UUID
        let file: String
        let tab: String
        let xid: Int
        let wid: Int
        let owner: Int32
        let original: String?
        let started: Double
        var base: String { Paths.dir + "/video-" + key.uuidString }
        var status: String { (try? String(contentsOfFile: base + ".status", encoding: .utf8)) ?? "" }
        var approved: Bool { FileManager.default.fileExists(atPath: base + ".ok") }
        var stopping: Bool { FileManager.default.fileExists(atPath: base + ".stop") }
        func write(_ suffix: String, _ value: String = "") throws {
            try value.write(toFile: base + suffix, atomically: true, encoding: .utf8)
        }
        func clear() {
            for suffix in [".status", ".ok", ".stop"] { _ = unlink(base + suffix) }
            _ = unlink(Video.statePath)
        }
    }

    static func state() throws -> State? {
        guard let data = FileManager.default.contents(atPath: statePath) else { return nil }
        guard let s = try? JSONDecoder().decode(State.self, from: data) else {
            throw ToolError("Unrecognized video.json. Wait for any previous recording to finish, then move the old state file aside.")
        }
        return s
    }

    private static func lock() throws -> Int32 {
        let fd = open(Paths.dir + "/video.lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ToolError("Cannot open the video lock.") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw ToolError("A recording is still running.")
        }
        return fd
    }

    // Reject directories, symlinks and special files. Check identity again before publication.
    static func identity(_ path: String) throws -> String? {
        guard path.hasPrefix("/"), path.lowercased().hasSuffix(".mp4"), !path.utf8.contains(0) else {
            throw ToolError("Video needs an absolute .mp4 file path.")
        }
        var st = stat()
        guard lstat(path, &st) == 0 else {
            if errno == ENOENT { return nil }
            throw ToolError("Cannot inspect video destination.")
        }
        guard st.st_mode & S_IFMT == S_IFREG else { throw ToolError("Video destination must be a regular file.") }
        return "\(st.st_dev):\(st.st_ino):\(st.st_ctimespec.tv_sec):\(st.st_ctimespec.tv_nsec)"
    }

    static func publish(_ temp: String, to path: String, original: String?) throws {
        guard try identity(path) == original else { throw ToolError("Video destination changed during recording.") }
        let rc = original == nil ? renamex_np(temp, path, UInt32(RENAME_EXCL)) : rename(temp, path)
        guard rc == 0 else { throw ToolError("Cannot save recording: " + String(cString: strerror(errno))) }
    }

    // Called serially by the daemon. Only the client waits for capture and finalization.
    static func start(wid: Int, xid: Int, file: String, tab: String) throws -> String {
        guard Capture.onScreen(wid), let owner = Capture.window(wid)?.pid else {
            throw ToolError("The tab's window is not on this desktop (another Space, minimized or hidden). Move it here before recording.")
        }
        let original = try identity(file)
        guard let exe = Bundle.main.executableURL else { throw ToolError("Cannot locate safari.") }
        let fd = try lock()
        defer { close(fd) }
        if let old = try state() {
            if old.status.isEmpty && (0..<15).contains(now - old.started) { throw ToolError("Recording starting.") }
            old.clear()
        }
        let s = State(key: UUID(), file: file, tab: tab, xid: xid, wid: wid, owner: owner, original: original, started: now)
        try JSONEncoder().encode(s).write(to: URL(fileURLWithPath: statePath), options: .atomic)
        let p = Process()
        p.executableURL = exe
        p.arguments = ["--video", s.key.uuidString]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { s.clear(); throw error }
        return s.key.uuidString
    }

    static func stop(tab: String?) throws -> String {
        guard let s = try state() else { throw ToolError("Not recording.") }
        if !s.status.hasPrefix("done ") && !s.status.hasPrefix("error: ") {
            if let fd = try? lock() {
                close(fd)
                if now - s.started > 15 { s.clear(); throw ToolError("Recording helper exited without completing the file.") }
            }
        }
        if let tab, tab != s.tab { throw ToolError("Recording belongs to " + s.tab) }
        try s.write(".stop")
        return s.key.uuidString
    }

    static func stopQuietly() { _ = try? stop(tab: nil) }

    static func consume(_ key: String) {
        guard let s = try? state(), s.key.uuidString == key,
              s.status.hasPrefix("done ") || s.status.hasPrefix("error: ") else { return }
        s.clear()
    }

    static func wait(_ key: String, starting: Bool) throws -> String {
        guard let s = try state(), key == s.key.uuidString else { throw ToolError("Video session changed.") }
        defer {
            if starting && !s.approved { try? s.write(".stop") }
            if !starting || s.status.hasPrefix("error: ") {
                _ = try? Client.send("video", ["action": "consume", "key": key])
            }
        }
        let deadline = now + (starting ? 12 : 15)
        while now < deadline {
            let st = s.status
            if st.hasPrefix("error: ") { throw ToolError(String(st.dropFirst(7))) }
            if starting && st == "recording" {
                let reply = try Client.send("video", ["action": "confirm", "key": key])
                _ = try Client.checkedText(reply)
                return "recording \(s.tab) → \(s.file) (safari video stop ends it; at most 10 min)"
            }
            if !starting && st.hasPrefix("done ") {
                guard try identity(s.file) != nil,
                      let size = (try? FileManager.default.attributesOfItem(atPath: s.file)[.size]) as? Int, size > 0 else {
                    throw ToolError("The completed recording is missing.")
                }
                _ = try validate(URL(fileURLWithPath: s.file))
                return s.file + " " + ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) + " (" + st.dropFirst(5) + ")"
            }
            if starting && s.stopping { throw ToolError("Recording cancelled.") }
            if st.isEmpty && now - s.started > 11 { throw ToolError("No frame received. Check Screen Recording permission.") }
            usleep(80_000)
        }
        throw ToolError("Recording timed out. Check Screen Recording permission and window visibility.")
    }

    final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        var stream: SCStream?
        var started = false
        var frames = 0
        var firstPTS = CMTime.zero
        var lastPTS = CMTime.zero
        var failure: String?
        let q = DispatchQueue(label: "video")

        init(out: URL, width: Int, height: Int) throws {
            writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
            // HEVC Main (8-bit) through VideoToolbox; AVFoundation tags it hvc1.
            input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main_AutoLevel as String,
                    AVVideoExpectedSourceFrameRateKey: 60,
                ] as [String: Any],
            ])
            input.expectsMediaDataInRealTime = true
            super.init()
            guard writer.canAdd(input) else { throw ToolError("The HEVC encoder is not available.") }
            writer.add(input)
        }

        var last: CMSampleBuffer?
        var firstTime = 0.0
        var closing = false

        func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
            guard type == .screen, sb.isValid,
                  let att = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = att.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
            accept(sb)
        }

        // All writes to the recorder run on q, including errors from the stream delegate.
        func accept(_ sb: CMSampleBuffer) {
            guard !closing, failure == nil else { return }
            let pts = sb.presentationTimeStamp
            guard pts.isNumeric else { return }
            if !started {
                guard writer.startWriting() else { failure = writer.error?.localizedDescription ?? "writer start failed"; return }
                writer.startSession(atSourceTime: pts)
                started = true
            }
            guard writer.status == .writing else { failure = writer.error?.localizedDescription ?? "writer stopped"; return }
            guard input.isReadyForMoreMediaData else { return }
            guard input.append(sb) else { failure = writer.error?.localizedDescription ?? "frame rejected"; return }
            if frames == 0 { firstPTS = pts; firstTime = Video.now }
            frames += 1
            lastPTS = pts
            last = sb
        }

        func stream(_ stream: SCStream, didStopWithError error: Error) {
            q.async { self.failure = error.localizedDescription }
        }

        // No frames arrive while a window is idle. Extend the final image to the stop time.
        func finish(at stop: Double) throws -> Double {
            q.sync { closing = true }
            if let stream {
                let stopped = DispatchSemaphore(value: 0)
                stream.stopCapture { error in
                    if let error { self.q.async { self.failure = error.localizedDescription } }
                    stopped.signal()
                }
                guard stopped.wait(timeout: .now() + 3) == .success else { throw ToolError("Stream stop timed out.") }
            }
            let done = DispatchSemaphore(value: 0)
            let expected = try q.sync { () throws -> Double in
                if let failure { throw ToolError(failure) }
                guard let last else { throw ToolError("No frames recorded.") }
                let end = max(lastPTS, firstPTS + CMTime(seconds: max(1.0 / 60, stop - firstTime), preferredTimescale: 600))
                if (end - lastPTS).seconds >= 1.0 / 60 || frames == 1 {
                    var timing = CMSampleTimingInfo(duration: last.duration, presentationTimeStamp: end, decodeTimeStamp: .invalid)
                    var copy: CMSampleBuffer?
                    let rc = CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: last,
                        sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy)
                    let until = Video.now + 1
                    while !input.isReadyForMoreMediaData && Video.now < until { usleep(10_000) }
                    guard rc == noErr, let copy, input.isReadyForMoreMediaData, input.append(copy) else {
                        throw ToolError(writer.error?.localizedDescription ?? "Final frame rejected.")
                    }
                }
                input.markAsFinished()
                writer.endSession(atSourceTime: end)
                writer.finishWriting { done.signal() }
                return (end - firstPTS).seconds
            }
            guard done.wait(timeout: .now() + 5) == .success else { throw ToolError("Writer timed out.") }
            try q.sync {
                if let failure { throw ToolError(failure) }
                guard writer.status == .completed else { throw ToolError(writer.error?.localizedDescription ?? "Writer failed.") }
            }
            return try Video.validate(writer.outputURL, expected: expected)
        }
    }

    static func validate(_ url: URL, expected: Double? = nil) throws -> Double {
        let asset = AVURLAsset(url: url)
        let verified = DispatchSemaphore(value: 0)
        var duration = 0.0
        Task {
            defer { verified.signal() }
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let range = try? await track.load(.timeRange) { duration = range.duration.seconds }
        }
        guard verified.wait(timeout: .now() + 2) == .success, duration > 0, expected.map({ abs(duration - $0) <= 0.25 }) ?? true else {
            throw ToolError("Unreadable video or invalid duration.")
        }
        return duration
    }

    static func helperMain(_ key: String) -> Int32 {
        guard let s = try? state(), s.key.uuidString == key else { return 2 }
        // The daemon releases the launch lock as soon as Process.run returns.
        var fd: Int32?
        for _ in 0..<100 {
            fd = try? lock()
            if fd != nil { break }
            usleep(10_000)
        }
        guard let fd, (try? state())?.key == s.key else { return 2 }
        defer { close(fd) }
        func fail(_ m: String) -> Int32 { try? s.write(".status", "error: " + m); return 1 }
        let directory = URL(fileURLWithPath: s.file).deletingLastPathComponent().appendingPathComponent(".safari-" + key)
        let out = directory.appendingPathComponent("recording.mp4").path
        do {
            guard try identity(s.file) == s.original else { return fail("Video destination changed during startup.") }
            try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard mkdir(directory.path, 0o700) == 0 else { return fail("Cannot create private recording directory.") }
        } catch { return fail(error.localizedDescription) }
        var preserve = false
        defer { if !preserve { _ = unlink(out); _ = rmdir(directory.path) } }
        let wid = s.wid
        signal(SIGINT) { _ in videoStopRequested = 1 }
        signal(SIGTERM) { _ in videoStopRequested = 1 }
        _ = CGMainDisplayID()  // a command-line process must touch the window server first
        var window: SCWindow?
        var err: String?
        let got = DispatchSemaphore(value: 0)
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, e in
            window = content?.windows.first { Int($0.windowID) == wid }
            err = e?.localizedDescription
            got.signal()
        }
        let t0 = now
        while got.wait(timeout: .now()) == .timedOut {
            if now - t0 > 5 { return fail("ScreenCaptureKit did not answer") }
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        guard let w = window, w.isOnScreen, w.owningApplication?.processID == s.owner, w.owningApplication?.bundleIdentifier == "com.apple.Safari" else {
            return fail("Could not find the window to record (\(err ?? "not listed")). Recording needs Screen Recording permission for the app running safari (your terminal).")
        }
        let filter = SCContentFilter(desktopIndependentWindow: w)
        let scale = CGFloat(filter.pointPixelScale)
        // Even sizes for the encoder.
        let width = Int(w.frame.width * scale) & ~1, height = Int(w.frame.height * scale) & ~1
        guard width > 0, height > 0 else { return fail("Empty window bounds.") }
        let cfg = SCStreamConfiguration()
        cfg.width = width
        cfg.height = height
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.showsCursor = true
        cfg.ignoreShadowsSingleWindow = true
        cfg.queueDepth = 6
        let rec: Recorder
        do { rec = try Recorder(out: URL(fileURLWithPath: out), width: width, height: height) } catch let e as ToolError { return fail(e.msg) } catch { return fail("\(error)") }
        let stream = SCStream(filter: filter, configuration: cfg, delegate: rec)
        rec.stream = stream
        do { try stream.addStreamOutput(rec, type: .screen, sampleHandlerQueue: rec.q) } catch { return fail("\(error.localizedDescription)") }
        var startErr: String?
        let started = DispatchSemaphore(value: 0)
        stream.startCapture { e in startErr = e?.localizedDescription; started.signal() }
        while started.wait(timeout: .now()) == .timedOut {
            if now - s.started > 10 { return fail("ScreenCaptureKit start timed out.") }
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        if let startErr { return fail(startErr) }
        var announced = false
        let begin = now
        do {
            while videoStopRequested == 0 && !s.stopping && now - begin < maxSeconds {
                let (frames, failure) = rec.q.sync { (rec.frames, rec.failure) }
                if let failure { return fail(failure) }
                if !announced && frames > 0 {
                    try s.write(".status", "recording")
                    announced = true
                }
                if !s.approved && now - s.started > 15 { return fail("No confirmed recording target.") }
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
            guard s.approved else { return fail("Recording cancelled before target confirmation.") }
            let secs = try rec.finish(at: now)
            preserve = true
            do { try publish(out, to: s.file, original: s.original) }
            catch { return fail("Could not publish recording. Recover it at " + out) }
            preserve = false
            let frames = rec.q.sync { rec.frames }
            try s.write(".status", String(format: "done %.1f s, %d frames, %dx%d HEVC", secs, frames, width, height))
            return 0
        } catch let e as ToolError { return fail(e.msg) }
        catch { return fail(error.localizedDescription) }
    }
}

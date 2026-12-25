import AVFoundation
import Photos
import os
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

struct MovieProfile: Hashable {
    let width: Int32
    let height: Int32
    let pro: Bool
    var aspect:CGFloat { CGFloat(width)/CGFloat(height) }
    var full:Bool { width*3 == height*4 }
    static let variants:[String:AVVideoCodecType] = [
        "ProRes 422":.proRes422, "ProRes 422 HQ":.proRes422HQ,
        "ProRes 422 LT":.proRes422LT, "ProRes 422 Proxy":.proRes422Proxy
    ]
    let fps: Int32
    let hdr: Bool
    var name: String {
        let size = full ? "4:3 \(width)×\(height)" : (width == 3840 ? "4K" : width == 1920 ? "HD 1080p" : "720p")
        return "\(size) \(fps) " + (hdr ? "HLG" : "SDR") + (pro ? " · 422" : "")
    }
    static func choices(_ d: AVCaptureDevice) -> [MovieProfile:AVCaptureDevice.Format] {
        var result: [MovieProfile:AVCaptureDevice.Format] = [:]
        for format in d.formats {
            let desc = format.formatDescription
            let dim = CMVideoFormatDescriptionGetDimensions(desc)
            let standard = dim.width * 9 == dim.height * 16 && [3840,1920,1280].contains(dim.width)
            let full = dim.width * 3 == dim.height * 4 && dim.width >= 1920
            guard standard || full, !format.isVideoBinned,
                  !format.unsupportedCaptureOutputClasses.contains(where:{ $0 == AVCaptureMovieFileOutput.self }) else { continue }
            let type = CMFormatDescriptionGetMediaSubType(desc)
            let pro = type == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
            let hdr = type == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            guard pro || hdr || type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
                  type == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else { continue }
            guard format.supportedColorSpaces.contains(hdr ? .HLG_BT2020 : .sRGB) else { continue }
            for fps: Int32 in [24,25,30,50,60] {
                guard format.videoSupportedFrameRateRanges.contains(where: {
                    $0.minFrameRate <= Double(fps) && Double(fps) <= $0.maxFrameRate
                }) else { continue }
                let key = MovieProfile(width:dim.width,height:dim.height,pro:pro,fps:fps,hdr:hdr)
                if result[key] == nil { result[key] = format }
            }
        }
        return result
    }
}

// Stage the exact bytes until PhotoKit confirms ingestion. Keep pending captures
// private and out of iCloud device backups. A macro's JPEG and PNG share a stem.
enum CaptureCheckpoint {
    // This marker survives a process exit before UserDefaults flushes. It records
    // interrupted setup only, never asserts that an interruption was a crash.
    private static let path = URL.applicationSupportDirectory.appendingPathComponent("CameraStart.txt")
    static let interruptedSetup = try? String(contentsOf:path,encoding:.utf8)
    static func setup(_ stage:String) {
        _ = interruptedSetup
        try? FileManager.default.createDirectory(at:path.deletingLastPathComponent(),withIntermediateDirectories:true)
        try? (CaptureEntry.buildLabel + " · " + stage).write(to:path,atomically:true,encoding:.utf8)
        log(stage)
    }
    static func setupDone() {
        try? FileManager.default.removeItem(at:path)
    }
    private static let key = "photeryn.activeStep"
    static let previous = UserDefaults.standard.string(forKey:key)

    static let historyKey = "photeryn.captureLog"
    private static let lock = NSLock()
    static func log(_ event:String) {
        lock.lock()
        defer { lock.unlock() }
        let defaults = UserDefaults.standard
        let time = Date().formatted(date:.abbreviated,time:.standard)
        let line = "\(time) · \(os_proc_available_memory()/1048576) MiB available · \(event.replacingOccurrences(of:"\n",with:" · ").prefix(220))"
        let prior = defaults.string(forKey:historyKey) ?? ""
        defaults.set(([line] + prior.components(separatedBy:"\n").prefix(29)).joined(separator:"\n"),forKey:historyKey)
    }
    static func mark(_ step:String) {
        log(step)
        _ = previous
        UserDefaults.standard.set(CaptureEntry.buildLabel + " · " + step, forKey:key)
    }

    static func clear() {
        _ = previous
        UserDefaults.standard.removeObject(forKey:key)
    }
}

private enum CaptureStore {
    static var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("PendingCaptures", isDirectory: true)
    }
    static func newURL(_ ext: String) throws -> URL {
        var folder = directory
        try FileManager.default.createDirectory(at:folder, withIntermediateDirectories:true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        return folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }
    static func firstPending(after previous:URL? = nil) -> URL? {
        let urls = (try? FileManager.default.contentsOfDirectory(at:directory,
                        includingPropertiesForKeys:nil, options:.skipsHiddenFiles)) ?? []
        let allowed = ["jpg","photo","proxy","mov","png"]
        let files = Set(urls)
        let pending = urls.filter { url in
            guard allowed.contains(url.pathExtension) else { return false }
            let composite = url.deletingPathExtension().appendingPathExtension("png")
            return url.pathExtension != "jpg" || !files.contains(composite)
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        // A permanently unreadable proxy must never block the rest of the queue.
        if let previous, let i = pending.firstIndex(of:previous), i + 1 < pending.count {
            return pending[i + 1]
        }
        return pending.first
    }
    static func dimensions(_ source:CGImageSource?) -> String {
        guard let source,
              let p = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w = p[kCGImagePropertyPixelWidth] as? NSNumber,
              let h = p[kCGImagePropertyPixelHeight] as? NSNumber else { return "" }
        return "\(w.intValue) × \(h.intValue) · " + NativeSize.title(w.intValue * h.intValue)
    }
}

// Keep a local, removable index without reading the user's photo library.
struct CaptureEntry: Codable, Identifiable {
    let id: UUID
    let date: Date
    let mode: String
    let note: String
    let size: String
    let version: String
    static var buildLabel: String {
        let release = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "–"
        let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "–"
        return "\(release) (Build \(build))"
    }
    var stem: String { "PHOTERYN-" + mode.replacingOccurrences(of:" ",with:"-") + "-" + String(id.uuidString.prefix(8)) }
    static var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("CaptureHistory",isDirectory:true)
    }
    func path(_ suffix:String) -> URL {
        Self.directory.appendingPathComponent(id.uuidString + suffix)
    }
    static var enabled: Bool { UserDefaults.standard.object(forKey:"photeryn.history") as? Bool ?? true }

    static func list() -> [CaptureEntry] {
        let urls = (try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }.compactMap { file -> CaptureEntry? in
            try? JSONDecoder().decode(CaptureEntry.self,from:Data(contentsOf:file))
        }.sorted { $0.date > $1.date }
    }
    func remove() throws {
        for suffix in [".jpg","-original.jpg",".json"] where FileManager.default.fileExists(atPath:path(suffix).path) {
            try FileManager.default.removeItem(at:path(suffix))
        }
    }
    func record(result:URL?, original:URL?, thumbnail:BandPreview? = nil) throws {
        guard Self.enabled else { return }
        var folder = Self.directory
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        try JSONEncoder().encode(self).write(to:path(".json"),options:.atomic)
        func preview(_ file:URL?, _ name:String) throws {
            guard let file else { return }
            if file.pathExtension == "png",
               let source = CGImageSourceCreateWithURL(file as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
               let info = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
               let w = info[kCGImagePropertyPixelWidth] as? Int,
               let h = info[kCGImagePropertyPixelHeight] as? Int {
                try Merge.checkBudget(pixels:Double(w) * Double(h), bytesPerPixel:12,
                                      available:Double(os_proc_available_memory()))
            }
            guard let src = CGImageSourceCreateWithURL(file as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
                  let image = CGImageSourceCreateThumbnailAtIndex(src,0,[
                    // Avoid a full sensor decode solely for Gallery. Use embedded previews on large originals.
                    kCGImageSourceCreateThumbnailFromImageIfAbsent:file.pathExtension != "photo",
                    kCGImageSourceCreateThumbnailWithTransform:true,
                    kCGImageSourceThumbnailMaxPixelSize:1600] as CFDictionary),
                  let bytes = UIImage(cgImage:image).jpegData(compressionQuality:0.94) else { return }
            try bytes.write(to:path(name),options:.atomic)
        }
        try autoreleasepool { try preview(original,"-original.jpg") }
        try autoreleasepool {
            if let thumbnail {
                guard let image = thumbnail.image, let data = UIImage(cgImage:image).jpegData(compressionQuality:0.94)
                    else { throw Problem("Gallery preview unavailable.") }
                try data.write(to:path(".jpg"),options:.atomic)
            } else { try preview(result,".jpg") }
        }
    }
}

private func exposureNote(_ data:Data) -> String {
    guard let src = CGImageSourceCreateWithData(data as CFData,nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [String:Any],
          let exif = props[kCGImagePropertyExifDictionary as String] as? [String:Any],
          let time = (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue,
          let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first,
          time.isFinite, time > 0 else { return "" }
    let shutter = time < 0.5 ? String(format:"1/%.0f s",1/time) : String(format:"%.2f s",time)
    return "ISO \(iso.intValue) · " + shutter
}

private var singleDetail: Bool {
    UserDefaults.standard.object(forKey:"photeryn.singleDetail15") as? Bool ?? true
}

private var detailEnabled: Bool {
    UserDefaults.standard.object(forKey:"photeryn.detail") as? Bool ?? true
}

final class Camera: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, AVCaptureFileOutputRecordingDelegate {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label:"photeryn.capture")
    private var photo = AVCapturePhotoOutput()
    private let movie = AVCaptureMovieFileOutput()
    private var device: AVCaptureDevice?
    private var rawType: OSType?
    private var sweep: FocusSweep?
    @Published private(set) var macroTotal = 0
    @Published private(set) var macroStep = 0
    @Published private(set) var macroBlending = false
    @Published private(set) var canCancelMacro = false
    @Published private(set) var macroMegapixels = 0
    @Published private(set) var sizes: [String:String] = [:]
    @Published var resolution = UserDefaults.standard.string(forKey:"photeryn.resolution") ?? "Maximum" {
        didSet { UserDefaults.standard.set(resolution,forKey:"photeryn.resolution") }
    }
    private var captureMode = "Photo"
    @Published private(set) var canStack = false
    @Published private(set) var lastPreview: URL?
    @Published private(set) var upscaleAt = Double.infinity
    @Published private(set) var lastCapture = ""
    private var requested = ""
    private var focusTapTime: TimeInterval?
    private var focusTarget = CGPoint(x:0.5,y:0.5)
    @Published private(set) var manualExposure = false
    @Published private(set) var lastDimensions = ""
    @Published private(set) var hasRecovery = false
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var pendingPhoto: (data: Data, proxy: Bool)?
    private var processingError: Error?
    private var retryCursor: URL?
    private var permissionRequest: UUID?

    // Called from the view on the main queue. Never start a stale request
    // after the user cancels while the Photos prompt is still up.
    func automaticMacro(studio:Bool = false) {
        guard ready, !busy, !video else { return }
        let a = markA, b = markB
        guard studio || (a == nil) == (b == nil) else {
            status = "Mark both depths or select Auto."
            return
        }
        let id = UUID()
        permissionRequest = id
        canCancelMacro = true
        busy = true
        status = "Hold still · settling focus"
        PHPhotoLibrary.requestAuthorization(for:.addOnly) { [self] auth in
            DispatchQueue.main.async { [self] in
                guard permissionRequest == id else { return }
                permissionRequest = nil
                guard auth == .authorized || auth == .limited else {
                    finish("Enable Photos access to save the stack."); return
                }
                queue.async { self.beginMacro(studio:studio, a:a, b:b) }
            }
        }
    }
    func cancelMacro() {
        guard canCancelMacro else { return }
        canCancelMacro = false
        if permissionRequest != nil {
            permissionRequest = nil
            finish("Capture cancelled")
        } else {
            queue.async { self.sweep?.cancel() }
        }
    }

    private func beginMacro(studio:Bool, a:Float?, b:Float?) {
        guard session.isRunning, !session.isInterrupted,
              photo.connection(with:.video)?.isActive == true else {
            finish("Camera interrupted. Reopen the camera and try again."); return
        }
        guard let d = device, d.position == .back,
              d.deviceType == .builtInUltraWideCamera || (studio && d.deviceType == .builtInWideAngleCamera),
              d.isLockingFocusWithCustomLensPositionSupported, d.isFocusModeSupported(.locked),
              d.isFocusModeSupported(.continuousAutoFocus) else {
            finish("Automatic focus unavailable on this lens."); return
        }
        guard !photo.isAutoDeferredPhotoDeliveryEnabled else {
            finish("Reopen the stack mode to start an immediate capture."); return
        }
        guard let job = FocusSweep(d,photo,queue,studio:studio) else {
            finish("No suitable JPEG size for a stack on this lens."); return
        }
        if !studio, let a, let b {
            let stored = UserDefaults.standard.integer(forKey:"photeryn.planes")
            let count = [5,9,15].contains(stored) ? stored : 9
            guard let bracket = SweepPlan.bracket(a,b,anchor:d.lensPosition,count:count) else {
                finish("Reset the focus range and mark two different depths."); return
            }
            job.bracket = bracket
        }
        captureMode = studio ? "Studio" : "Macro Stack"
        CaptureCheckpoint.mark(captureMode + " · capture")
        alignOutput(photo)
        sweep = job
        let megapixels = job.megapixels
        job.progress = { [weak self] step, total, blending, text in
            if blending { self?.pauseForStill() }
            DispatchQueue.main.async { [weak self] in
                self?.macroMegapixels = megapixels
                if blending { self?.canCancelMacro = false }
                self?.macroStep = step
                self?.macroTotal = total
                self?.macroBlending = blending
                self?.status = text
            }
        }
        job.done = { [weak self] result in
            guard let self else { return }
            let report = self.sweep?.report
            let preview = self.sweep?.thumbnail
            let reason = self.sweep?.fallbackReason
            self.sweep = nil
            switch result {
            case .failure(let error):
                self.finish(error.localizedDescription)
            case .success(let url):
                self.notice(self.captureMode + " · saving to Photos")
                self.submit(url,burst:true,report:report,reason:reason,thumbnail:url.pathExtension == "png" ? preview : nil)
            }
        }
        let recent = focusTapTime.map { ProcessInfo.processInfo.systemUptime - $0 < 6 } ?? false
        focusTapTime = nil
        job.begin(session, target:focusTarget, recentTap:recent)
    }
    @Published private(set) var torchLevel = 0
    @Published private(set) var markA: Float?
    @Published private(set) var markB: Float?
    func clearMarks() {
        markA = nil
        markB = nil
    }
    func markFocus(first:Bool) {
        guard ready, !busy, let lens = lenses.first(where: { $0.uniqueID == selected }),
              !lens.isAdjustingFocus else { status = "Wait for focus to settle."; return }
        let position = lens.lensPosition
        if let other = first ? markB : markA, abs(position-other) < 0.005 {
            status = "Tap a different depth, wait for focus, then mark again."
            return
        }
        if first { markA = position } else { markB = position }
        status = markA != nil && markB != nil ? "Focus range set." : "Tap the other depth, then mark it."
    }
    private func extinguish() {
        locked { lens in
            if lens.hasTorch, lens.isTorchModeSupported(.off) { lens.torchMode = .off }
        }
        DispatchQueue.main.async { self.torchLevel = 0 }
    }
    func light(_ percent:Int) {
        if percent == 0 { queue.async { self.extinguish() }; return }
        guard ready, !busy, (1...100).contains(percent) else { return }
        queue.async { [self] in
            guard let lens = device, lens.hasTorch, lens.isTorchAvailable, lens.isTorchModeSupported(.on),
                  session.isRunning, !session.isInterrupted else { notice("Light unavailable on this camera."); return }
            do {
                try lens.lockForConfiguration()
                defer { lens.unlockForConfiguration() }
                try lens.setTorchModeOn(level:percent == 100 ? AVCaptureDevice.maxAvailableTorchLevel : Float(percent)/100)
                if lens.exposureMode == .locked && lens.isExposureModeSupported(.continuousAutoExposure) {
                    lens.exposureMode = .continuousAutoExposure
                }
                DispatchQueue.main.async { self.torchLevel = percent; self.status = "" }
            } catch { notice("Light unavailable. Try a lower level.") }
        }
    }

    @Published private(set) var exportPercent:Int?
    @Published var status = "Starting camera."
    @Published var ready = false
    @Published var busy = false
    @Published var recording = false
    @Published var lenses: [AVCaptureDevice] = []
    @Published var selected = ""
    @Published var formats = ["JPEG"]
    @Published var flashes = ["Off"]
    @Published var ranges: [String:ClosedRange<Double>] = [:]
    @Published var values: [String:Double] = [:]
    @Published var maximum = ""
    @Published var video = false
    @Published private(set) var profiles: [MovieProfile] = []
    @Published private(set) var profile: MovieProfile?
    @Published private(set) var codecs: [String] = []
    @Published var codec = "Auto"
    @Published private(set) var bitrate = 0
    private let frames = AVCaptureVideoDataOutput()
    private let samples = AVCaptureAudioDataOutput()
    private var recordingJob: RateRecorder?
    func chooseRate(_ rate:Int) {
        guard !busy, !recording, video, rate != bitrate, let lens = lenses.first(where:{$0.uniqueID == selected}) else { return }
        bitrate = rate
        configure(lens,true,movieProfile:profile)
    }

    func notice(_ s:String) { DispatchQueue.main.async { self.status = s } }
    private var observers:[NSObjectProtocol] = []
    private var singleID:Int64?
    private var shotStart:Double?
    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }
    private func watchSession() {
        guard observers.isEmpty else { return }
        CaptureCheckpoint.log("Launch · " + CaptureEntry.buildLabel)
        let center = NotificationCenter.default
        for name in [AVCaptureSession.runtimeErrorNotification,AVCaptureSession.wasInterruptedNotification,
                     AVCaptureSession.interruptionEndedNotification,UIApplication.didReceiveMemoryWarningNotification] {
            let source:AnyObject? = name == UIApplication.didReceiveMemoryWarningNotification ? nil : session
            observers.append(center.addObserver(forName:name,object:source,queue:nil) { [weak self] note in
                let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
                let reason = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber
                let info = error.map { "\($0.domain) \($0.code) " + $0.localizedDescription } ?? reason?.stringValue ?? ""
                CaptureCheckpoint.log(name.rawValue + " " + info)
                guard let self else { return }
                if name == AVCaptureSession.wasInterruptedNotification { self.notice("Camera interrupted.")
                    self.queue.async { self.recordingJob?.stop() } }
                if name == AVCaptureSession.runtimeErrorNotification {
                    self.notice("Camera error · " + info)
                }
                if name == AVCaptureSession.interruptionEndedNotification || error?.code == AVError.Code.mediaServicesWereReset.rawValue {
                    self.queue.async {
                        if !self.backgrounded && !self.pausedForStill && self.device != nil && !self.session.isRunning {
                            self.session.startRunning()
                        }
                        DispatchQueue.main.async {
                            if self.session.isRunning && !self.busy && self.status == "Camera interrupted." { self.status = "" }
                        }
                    }
                }
            })
        }
    }
    @Published private(set) var needsRestart = false
    @Published private(set) var recoveryPreview = false
    @Published private(set) var exposureHeld = false
    func holdExposure() {
        guard ready, !busy, !manualExposure else { return }
        let hold = !exposureHeld
        queue.async { [self] in
            locked { lens in
                let mode:AVCaptureDevice.ExposureMode = hold ? .locked : .continuousAutoExposure
                guard lens.isExposureModeSupported(mode) else { return }
                guard lens.exposureMode != .custom else { return }
                lens.exposureMode = mode
                DispatchQueue.main.async { self.exposureHeld = hold }
            }
        }
    }
    private var changing = false
    private var recoveryMode = false
    func start(recover:Bool = false) {
        guard !changing else { return }
        if !recover, let interrupted = CaptureCheckpoint.interruptedSetup {
            needsRestart = true
            status = "Camera setup was interrupted.\n" + interrupted
            return
        }
        ready = false
        recoveryMode = recover
        needsRestart = false
        changing = true
        CaptureCheckpoint.setup("Camera permission")
        watchSession()
        queue.async { self.refreshRecovery() }
        AVCaptureDevice.requestAccess(for:.video) { ok in
            guard ok else {
                CaptureCheckpoint.setupDone()
                DispatchQueue.main.async { self.changing = false; self.status = "Enable Camera access in Settings. Merge is available offline." }
                return
            }
            CaptureCheckpoint.setup("Discovering lenses")
            let discovered = AVCaptureDevice.DiscoverySession(deviceTypes:[.builtInWideAngleCamera,.builtInUltraWideCamera,.builtInTelephotoCamera],mediaType:.video,position:.unspecified).devices
            let front = discovered.first { $0.position == .front && $0.deviceType == .builtInUltraWideCamera }
                ?? discovered.first { $0.position == .front }
            let list = discovered.filter { $0.position == .back } + [front].compactMap { $0 }
            DispatchQueue.main.async {
                self.changing = false
                self.lenses = list
                if let d = list.first(where:{$0.position == .back && $0.deviceType == .builtInWideAngleCamera}) ?? list.first {
                    self.configure(d,false)
                } else { CaptureCheckpoint.setupDone(); self.status = "No camera detected. Open Merge to import photos." }
            }
        }
    }
    func configure(_ d:AVCaptureDevice,_ filming:Bool,_ automaticStack:Bool = false, closeUp:Bool = false, movieProfile: MovieProfile? = nil) {
        guard !busy, !recording, !changing else { return }
        changing = true
        ready = false
        needsRestart = false
        exposureHeld = false
        let simple = recoveryMode && !filming
        recoveryMode = false
        clearMarks()
        status = "Preparing."
        let desired = movieProfile ?? profile
        let policy = resolution
        let custom = filming && bitrate > 0 && desired?.hdr == false && desired?.pro == false && movieProfile == profile
        if !custom { bitrate = 0 }
        if filming && AVCaptureDevice.authorizationStatus(for:.audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for:.audio) { _ in DispatchQueue.main.async { self.changing = false; self.configure(d,true,automaticStack, movieProfile:movieProfile) } }
            return
        }
        queue.async { [self] in
            let name = (filming ? "Video" : (automaticStack ? "Burst" : "Photo")) + " · " + d.localizedName
            CaptureCheckpoint.setup(name + " · configuration")
            func failed(_ message:String) {
                CaptureCheckpoint.log(message)
                DispatchQueue.main.async { [self] in
                    self.changing = false
                    self.needsRestart = true
                    self.status = message
                }
            }
            extinguish()
            focusTapTime = nil
            if device?.uniqueID != d.uniqueID { focusTarget = CGPoint(x:0.5,y:0.5) }
            let reuse = !simple && !filming && session.isRunning && device?.uniqueID == d.uniqueID &&
                session.outputs.contains(where: { $0 === photo })
            if !reuse {
                device = nil
                rotation = nil
                if session.isRunning { session.stopRunning() }
            }
            session.beginConfiguration()
            if !reuse {
                session.outputs.forEach { session.removeOutput($0) }
                session.inputs.forEach { session.removeInput($0) }
                session.automaticallyConfiguresCaptureDeviceForWideColor = !filming
                if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
                if !filming { photo = AVCapturePhotoOutput() }
                let output: AVCaptureOutput = filming ? (custom ? frames as AVCaptureOutput : movie) : photo
                guard let input = try? AVCaptureDeviceInput(device:d),session.canAddInput(input) else {
                    session.commitConfiguration(); failed("Camera unavailable."); return
                }
                session.addInput(input)
            if filming, AVCaptureDevice.authorizationStatus(for:.audio) == .authorized,
               let mic = AVCaptureDevice.default(for:.audio),let audio = try? AVCaptureDeviceInput(device:mic),session.canAddInput(audio) { session.addInput(audio) }
            guard session.canAddOutput(output) else { session.commitConfiguration(); failed("Mode unavailable."); return }
            session.addOutput(output)
            if custom {
                frames.automaticallyConfiguresOutputBufferDimensions = false
                frames.deliversPreviewSizedOutputBuffers = false
                frames.alwaysDiscardsLateVideoFrames = true
                if session.inputs.contains(where: { $0.ports.contains { $0.mediaType == .audio } }) {
                    guard session.canAddOutput(samples) else {
                        session.commitConfiguration(); failed("Audio unavailable."); return
                    }
                    session.addOutput(samples)
                }
            }
            }
            let available = filming ? MovieProfile.choices(d) : [:]
            let options = available.keys.sorted { a,b in
                if a.full != b.full { return !a.full }
                if a.pro != b.pro { return !a.pro }
                if a.width != b.width { return a.width > b.width }
                if a.fps != b.fps { return a.fps < b.fps }
                return !a.hdr && b.hdr
            }
            var active: MovieProfile?
            if filming {
                let choice = desired.flatMap { available[$0] == nil ? nil : $0 }
                    ?? options.first(where: { !$0.hdr && $0.fps == 30 })
                if let choice, let format = available[choice] {
                    do {
                        try d.lockForConfiguration()
                        defer { d.unlockForConfiguration() }
                        if let issue = ConfigureMovieLens(d,format,choice.hdr,choice.fps) { throw Problem(issue) }
                        active = choice
                    } catch {
                        session.commitConfiguration()
                        failed("Video configuration unavailable. " + error.localizedDescription)
                        return
                    }
                } else if session.canSetSessionPreset(.hd4K3840x2160) {
                    session.sessionPreset = .hd4K3840x2160
                }
            } else {
                if !reuse && session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
                let best = d.activeFormat.supportedMaxPhotoDimensions.max(by: { Int($0.width)*Int($0.height) < Int($1.width)*Int($1.height) }) ?? CMVideoDimensions(width:0,height:0)
                if let issue = ConfigureNativePhoto(photo,d,!automaticStack && policy == "24 MP",simple,best) {
                    session.commitConfiguration()
                    failed("Photo configuration unavailable. " + issue)
                    return
                }
            }
            CaptureCheckpoint.setup(name + " · committing settings")
            session.commitConfiguration()
            if !reuse { rotation = AVCaptureDevice.RotationCoordinator(device:d, previewLayer:nil) }
            CaptureCheckpoint.setup(name + " · starting session")
            if !session.isRunning { session.startRunning() }
            guard session.isRunning else { failed("Camera could not start."); return }
            device = d
            CaptureCheckpoint.setup(name + " · lens controls")
            if !simple {
                locked { lens in
                    if let issue = PrepareLens(lens,closeUp,filming,focusTarget) { CaptureCheckpoint.log(issue) }
                }
            }
            let sweepOK = !simple && !filming && d.isLockingFocusWithCustomLensPositionSupported &&
                d.isFocusModeSupported(.locked) && d.isFocusModeSupported(.continuousAutoFocus) &&
                FocusSweep(d,photo,queue,studio:false) != nil
            var types = ["JPEG"], lights = ["Off"]
            var label = active?.name ?? "Auto"
            var sizeLabels = [String:String]()
            var encoders = ["Auto"]
            if filming, let connection = movie.connection(with:.video),
               movie.supportedOutputSettingsKeys(for:connection).contains(AVVideoCodecKey) {
                if movie.availableVideoCodecTypes.contains(.hevc) { encoders.append("HEVC") }
                if active?.hdr != true && movie.availableVideoCodecTypes.contains(.h264) { encoders.append("H.264") }
            }
            if active?.pro == true {
                encoders = MovieProfile.variants.keys.sorted().filter { name in
                    guard let type = MovieProfile.variants[name] else { return false }
                    return movie.availableVideoCodecTypes.contains(type)
                }
            } else if custom {
                encoders = ["HEVC","H.264"].filter {
                    frames.availableVideoCodecTypesForAssetWriter(writingTo:.mov).contains($0 == "HEVC" ? .hevc : .h264)
                }
            }
            if !filming {
                if photo.availablePhotoCodecTypes.contains(.hevc) { types.append("HEIF") }
                rawType = photo.availableRawPhotoPixelFormatTypes.first(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }) ?? photo.availableRawPhotoPixelFormatTypes.first
                if let t = rawType { types.append(AVCapturePhotoOutput.isAppleProRAWPixelFormat(t) ? "ProRAW" : "RAW") }
                if photo.supportedFlashModes.contains(.auto) { lights.append("Auto") }
                if photo.supportedFlashModes.contains(.on) { lights.append("On") }
                for size in d.activeFormat.supportedMaxPhotoDimensions {
                    let count = Int(size.width)*Int(size.height)
                    guard let key = NativeSize.tier(count), key != "24 MP" || photo.isAutoDeferredPhotoDeliverySupported else { continue }
                    sizeLabels[key] = NativeSize.title(count) + " · \(size.width)×\(size.height)"
                }
                let size = dimensions(for:d, maxDetail:true)
                let mp = Int((Double(size.width)*Double(size.height)/1e6).rounded(.down))
                label = "\(mp) MP"
            } else if (custom ? samples.connection(with:.audio) : movie.connection(with:.audio)) == nil { label += " · Silent" }
            let threshold = Double(d.activeFormat.videoZoomFactorUpscaleThreshold)
            var limits = ["Zoom":1.0...Double(min(10,d.activeFormat.videoMaxZoomFactor))]
            if d.isExposureModeSupported(.continuousAutoExposure) { limits["EV"] = Double(d.minExposureTargetBias)...Double(d.maxExposureTargetBias) }
            if d.isFocusModeSupported(.locked) && d.isLockingFocusWithCustomLensPositionSupported { limits["Focus"] = 0...1 }
            if d.isExposureModeSupported(.custom) {
                limits["ISO"] = Double(d.activeFormat.minISO)...Double(d.activeFormat.maxISO)
                let minimum = d.activeFormat.minExposureDuration.seconds
                let maximum = min(d.activeFormat.maxExposureDuration.seconds, active.map { 1/Double($0.fps) } ?? .infinity)
                if maximum > minimum && minimum > 0 { limits["Time"] = log2(minimum)...log2(maximum) }
            }
            if d.isLockingWhiteBalanceWithCustomDeviceGainsSupported && d.isWhiteBalanceModeSupported(.locked) { limits["WB"] = 2500...9000 }
            let kelvin = limits["WB"] == nil ? 5000.0 : Double(ReadKelvin(d))
            let defaults = ["Zoom":1.0,"EV":0,"Focus":Double(d.lensPosition),"ISO":Double(d.iso),"Time":log2(max(0.000001,d.exposureDuration.seconds)),"WB":kelvin.isFinite && kelvin > 0 ? min(9000,max(2500,kelvin)) : 5000]
            DispatchQueue.main.async { [self] in
                changing = false
                recoveryPreview = simple
                upscaleAt = max(1,threshold)
                manualExposure = false
                if filming {
                    profiles = options
                    profile = active
                    codecs = encoders
                    if !encoders.contains(codec) { codec = encoders.first ?? "Unavailable" }
                }
                if !filming && !automaticStack {
                    sizes = sizeLabels
                    if resolution.hasSuffix(" MP") && sizeLabels[resolution] == nil { resolution = "Maximum" }
                }
                canStack = sweepOK
                formats = types; flashes = lights; maximum = label; ranges = limits; values = defaults
                selected = d.uniqueID; video = filming; ready = true
                status = simple ? "Recovery preview · select Photo settings to restore the normal configuration." :
                    (filming && desired != nil && desired != active ? "Lens changed. Check video format." : "")
                CaptureCheckpoint.log(name + " · ready")
                CaptureCheckpoint.setupDone()
            }
        }
    }
    private func locked(_ action:(AVCaptureDevice)->Void) {
        guard let d = device else { return }
        do { try d.lockForConfiguration(); defer { d.unlockForConfiguration() }; action(d) }
        catch { notice(error.localizedDescription) }
    }
    func tap(_ point:CGPoint) {
        guard ready, !busy else { return }
        let held = exposureHeld
        queue.async { self.locked { d in
            self.focusTapTime = ProcessInfo.processInfo.systemUptime
            self.focusTarget = point
            if d.isFocusPointOfInterestSupported && d.isFocusModeSupported(.autoFocus) { d.focusPointOfInterest = point; d.focusMode = .autoFocus }
            if d.exposureMode != .custom && !held && d.isExposurePointOfInterestSupported && d.isExposureModeSupported(.autoExpose) { d.exposurePointOfInterest = point; d.exposureMode = .autoExpose }
        }}
    }
    func automatic(_ key:String) {
        guard ready, !busy else { return }
        let all = key == "All"
        let exposure = all || ["Time","ISO","EV"].contains(key)
        if exposure { exposureHeld = false; manualExposure = false; values["EV"] = 0 }
        if all { values["Zoom"] = 1 }
        queue.async { [self] in
            locked { d in
                if exposure && d.isExposureModeSupported(.continuousAutoExposure) {
                    if d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = CGPoint(x:0.5,y:0.5) }
                    d.exposureMode = .continuousAutoExposure
                    d.setExposureTargetBias(0,completionHandler:nil)
                }
                if (all || key == "Focus") && d.isFocusModeSupported(.continuousAutoFocus) {
                    self.focusTapTime = nil
                    self.focusTarget = CGPoint(x:0.5,y:0.5)
                    if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = self.focusTarget }
                    d.focusMode = .continuousAutoFocus
                }
                if (all || key == "WB") && d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    d.whiteBalanceMode = .continuousAutoWhiteBalance
                }
                if all { d.videoZoomFactor = 1 }
            }
        }
    }
    func adjust(_ key:String,_ v:Double) {
        guard ready, !busy, let limit = ranges[key], limit.contains(v) else { return }
        values[key] = v
        let firstManualChange = !manualExposure && (key == "ISO" || key == "Time")
        if firstManualChange || key == "EV" { exposureHeld = false }
        if firstManualChange { manualExposure = true }
        if key == "EV" { manualExposure = false }
        queue.async { self.locked { d in
            switch key {
            case "Focus": d.setFocusModeLocked(lensPosition:Float(v),completionHandler:nil)
            case "Zoom": d.videoZoomFactor = CGFloat(v)
            case "EV":
                d.exposureMode = .continuousAutoExposure
                d.setExposureTargetBias(Float(v),completionHandler:nil)
            case "ISO","Time":
                if firstManualChange {
                    let partner = key == "Time" ? "ISO" : "Time"
                    let value = key == "Time" ? Double(d.iso) : log2(max(0.000001,d.exposureDuration.seconds))
                    DispatchQueue.main.async {
                        if self.manualExposure, self.selected == d.uniqueID {
                            self.values[partner] = value
                        }
                    }
                }
                let time = CMTime(seconds:key == "Time" ? pow(2,v) : d.exposureDuration.seconds,preferredTimescale:1_000_000_000)
                let duration = CMTimeMaximum(d.activeFormat.minExposureDuration,CMTimeMinimum(time,d.activeFormat.maxExposureDuration))
                d.setExposureModeCustom(duration:key == "Time" ? duration : AVCaptureDevice.currentExposureDuration,iso:key == "ISO" ? Float(v) : AVCaptureDevice.currentISO,completionHandler:nil)
            case "WB":
                let tint = d.temperatureAndTintValues(for:d.deviceWhiteBalanceGains).tint
                var g = d.deviceWhiteBalanceGains(for:.init(temperature:Float(v),tint:tint.isFinite ? tint : 0))
                func limit(_ x:Float)->Float { min(d.maxWhiteBalanceGain,max(1,x)) }
                g.redGain = limit(g.redGain); g.greenGain = limit(g.greenGain); g.blueGain = limit(g.blueGain)
                d.setWhiteBalanceModeLocked(with:g,completionHandler:nil)
            default: break
            }
        }}
    }
    // These values are request ceilings. Only use exact advertised sizes. The
    // intermediate 18/24 MP paths require deferred processing on supported phones.
    private func dimensions(for lens:AVCaptureDevice, maxDetail:Bool) -> CMVideoDimensions {
        let ceiling = photo.maxPhotoDimensions
        func area(_ d:CMVideoDimensions) -> Int { Int(d.width) * Int(d.height) }
        let valid = lens.activeFormat.supportedMaxPhotoDimensions.filter { d in
            let pixels = area(d)
            guard d.width <= ceiling.width, d.height <= ceiling.height else { return false }
            if pixels <= 16_000_000 { return true }
            if pixels <= 26_000_000 { return photo.isAutoDeferredPhotoDeliveryEnabled }
            return maxDetail
        }
        return valid.max { area($0) < area($1) }
            ?? lens.activeFormat.supportedMaxPhotoDimensions.min { area($0) < area($1) }
            ?? ceiling
    }
    // Sample once per press. All frames of one sweep have identical orientation.
    private func alignOutput(_ output:AVCaptureOutput) {
        guard let c = output.connection(with:.video), let rotation else { return }
        let angle = rotation.videoRotationAngleForHorizonLevelCapture
        if c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
    }
    func shoot(_ format:String,_ flash:String, macro:Bool = false, gate:String? = nil) {
        guard ready, !busy else { return }
        busy = true
        status = ""
        if recording {
            queue.async {
                if let job = self.recordingJob { job.stop() }
                else { self.movie.stopRecording() }
            }
            return
        }
        let filming = video, policy = resolution, manual = manualExposure
        let encoder = codec, hdr = profile?.hdr == true, rate = bitrate, chosen = profile
        if filming { CaptureCheckpoint.log("Video · " + (chosen?.name ?? "Auto") + " · " + encoder + " · " + (rate == 0 ? "Auto" : "\(rate) Mbps")) }
        // Ask before capture. Deferred intermediates can expire while a prompt is open.
        PHPhotoLibrary.requestAuthorization(for:.addOnly) { [self] state in
            guard state == .authorized || state == .limited else {
                finish("Enable Photos access in Settings to capture."); return
            }
            queue.async { [self] in
                let output: AVCaptureOutput = filming ? (rate > 0 ? frames as AVCaptureOutput : movie) : photo
                guard let lens = device, session.isRunning, !session.isInterrupted,
                      output.connection(with:.video)?.isActive == true else {
                    finish("Camera interrupted. Try again."); return
                }
                if filming && rate > 0 {
                    guard let chosen, !chosen.pro, !chosen.hdr, ["HEVC","H.264"].contains(encoder) else {
                        finish("Choose an SDR codec or automatic rate."); return
                    }
                    do {
                        let job = try RateRecorder(video:frames,audio:samples,profile:chosen,codec:encoder,rate:rate,
                            angle:rotation?.videoRotationAngleForHorizonLevelCapture ?? 0,queue:queue) { [weak self] result in
                            guard let self else { return }
                            self.queue.async {
                                self.recordingJob = nil
                                switch result {
                                case .failure(let error): self.finish(error.localizedDescription)
                                case .success(let url): self.stageMovie(url)
                                }
                            }
                        }
                        recordingJob = job
                        job.start()
                        DispatchQueue.main.async { self.recording = true; self.busy = false }
                    } catch { finish(error.localizedDescription) }
                    return
                }
                alignOutput(output)
                if filming {
                    if chosen?.pro == true && MovieProfile.variants[encoder] == nil { finish("ProRes unavailable on this format."); return }
                    if encoder == "Unavailable" { finish("No supported codec for this format."); return }
                    if let connection = movie.connection(with:.video),
                       movie.supportedOutputSettingsKeys(for:connection).contains(AVVideoCodecKey) {
                        let type: AVVideoCodecType = MovieProfile.variants[encoder] ?? (encoder == "H.264" ? .h264 : .hevc)
                        if movie.availableVideoCodecTypes.contains(type) {
                            movie.setOutputSettings([AVVideoCodecKey:type],for:connection)
                        } else if encoder != "Auto" || hdr {
                            finish("Codec unavailable. Choose another video format."); return
                        } else {
                            movie.setOutputSettings([:],for:connection)
                        }
                    }
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mov")
                    movie.startRecording(to:url,recordingDelegate:self)
                    return
                }
                let settings: AVCapturePhotoSettings
                captureMode = gate != nil ? "Open Gate" : (macro ? "Macro Single" : "Photo")
                requested = format + " / " + lens.localizedName + String(format:" · %.2f×",Double(lens.videoZoomFactor))
                if let gate {
                    guard abs(lens.videoZoomFactor - 1) < 0.001 else {
                        finish("Return to native zoom for Open Gate."); return
                    }
                    requested += " · " + gate + " guide · uncropped"
                }
                if format.contains("RAW") {
                    guard let t = rawType, photo.availableRawPhotoPixelFormatTypes.contains(t) else {
                        finish("RAW unavailable on this camera."); return
                    }
                    settings = AVCapturePhotoSettings(rawPixelFormatType:t)
                    settings.photoQualityPrioritization = .speed
                } else {
                    let codec: AVVideoCodecType = format == "HEIF" ? .hevc : .jpeg
                    guard photo.availablePhotoCodecTypes.contains(codec) else {
                        finish("Select a supported format."); return
                    }
                    settings = AVCapturePhotoSettings(format:[AVVideoCodecKey:codec])
                    if manual || lens.exposureMode == .custom {
                        requested += " / manual exposure"
                        // Processed quality modes can change a photographer's ISO and time.
                        // Keep the default smallest supported dimensions and flash off.
                        settings.photoQualityPrioritization = .speed
                    } else {
                        settings.photoQualityPrioritization = photo.maxPhotoQualityPrioritization
                        let high = policy == "Maximum" || (policy == "Auto" &&
                            CapturePolicy.preferDetail(seconds:lens.exposureDuration.seconds, iso:lens.iso, flash:flash))
                        let size: CMVideoDimensions
                        if policy.hasSuffix(" MP") {
                            guard let exact = lens.activeFormat.supportedMaxPhotoDimensions.first(where:{
                                NativeSize.tier(Int($0.width)*Int($0.height)) == policy
                            }), policy != "24 MP" || photo.isAutoDeferredPhotoDeliveryEnabled else {
                                finish("Selected size unavailable. Choose another size."); return
                            }
                            size = exact
                        } else { size = dimensions(for:lens,maxDetail:high) }
                        requested += " / " + policy + " / requested \(size.width) x \(size.height)"
                        if size.width > 0, size.height > 0 { settings.maxPhotoDimensions = size }
                        let mode: AVCaptureDevice.FlashMode = flash == "On" ? .on : (flash == "Auto" ? .auto : .off)
                        if lens.torchMode != .on, photo.supportedFlashModes.contains(mode) { settings.flashMode = mode }
                    }
                }
                pendingPhoto = nil
                processingError = nil
                singleID = settings.uniqueID
                shotStart = ProcessInfo.processInfo.systemUptime
                let ticket = settings.uniqueID
                queue.asyncAfter(deadline:.now()+40) { [weak self] in
                    guard let self, self.singleID == ticket else { return }
                    self.singleID = nil
                    self.pendingPhoto = nil
                    self.finish("Capture timed out. Check Settings → Capture log.")
                }
                CaptureCheckpoint.mark(captureMode + " · capture · " + requested)
                if let reason = SubmitStill(photo,settings,self) {
                    singleID = nil
                    finish(captureMode + " · camera rejected settings · " + reason)
                }
            }
        }
    }
    private func refreshRecovery() {
        let available = CaptureStore.firstPending() != nil
        DispatchQueue.main.async { self.hasRecovery = available }
    }
    // Session-queue only. Free the live capture pipeline once the last
    // delegate has finished, before registration, export and preview decode.
    private var pausedForStill = false
    private var backgrounded = false
    private func pauseForStill() {
        guard session.isRunning, !movie.isRecording, !pausedForStill else { return }
        processingStill = true
        pausedForStill = true
        session.stopRunning()
        DispatchQueue.main.async { self.torchLevel = 0 }
    }
    private func resumeStill() {
        guard pausedForStill, !backgrounded else { return }
        pausedForStill = false
        if !session.isRunning { session.startRunning() }
    }
    private var processingStill = false
    func setBackground(_ value:Bool) {
        queue.async { [self] in
            backgrounded = value
            if value { recordingJob?.stop() }
            if !processingStill { resumeStill() }
        }
    }
    func finish(_ text:String) {
        queue.async { [self] in
            processingStill = false
            resumeStill()
            completeCapture(text)
        }
    }
    private func completeCapture(_ text:String) {
        let elapsed = shotStart.map { String(format:"%.2f s · ",ProcessInfo.processInfo.systemUptime - $0) } ?? ""
        shotStart = nil
        CaptureCheckpoint.log(elapsed + text)
        CaptureCheckpoint.clear()
        refreshRecovery()
        DispatchQueue.main.async { [self] in
            macroStep = 0; macroTotal = 0; macroBlending = false
            canCancelMacro = false; macroMegapixels = 0
            exportPercent = nil
            status = text; busy = false; recording = false
        }
    }

    // The UI permits one in-flight single shot. Serialize both delegate callbacks
    // and finalize once, even when both report the same error.
    func photoOutput(_ output:AVCapturePhotoOutput,didFinishProcessingPhoto shot:AVCapturePhoto,error:Error?) {
        let id = shot.resolvedSettings.uniqueID
        let bytes = shot.fileDataRepresentation()
        queue.async { [self] in
            guard singleID == id else { return }
            processingError = error
            if let bytes { pendingPhoto = (bytes,false) }
        }
    }
    func photoOutput(_ output:AVCapturePhotoOutput,didFinishCapturingDeferredPhotoProxy proxy:AVCaptureDeferredPhotoProxy?,error:Error?) {
        let id = proxy?.resolvedSettings.uniqueID
        let bytes = proxy?.fileDataRepresentation()
        queue.async { [self] in
            guard singleID != nil, id == nil || singleID == id else { return }
            processingError = error
            if let bytes { pendingPhoto = (bytes,true) }
        }
    }
    func photoOutput(_ output:AVCapturePhotoOutput,didFinishCaptureFor settings:AVCaptureResolvedPhotoSettings,error:Error?) {
        queue.async { [self] in
            guard settings.uniqueID == singleID else { return }
            singleID = nil
            guard let shot = pendingPhoto else {
                finish((error ?? processingError)?.localizedDescription ?? "Capture failed."); return
            }
            pendingPhoto = nil
            if !shot.proxy {
                let metadata = exposureNote(shot.data)
                if !metadata.isEmpty { requested += "\n" + metadata }
            }
            var staged: URL?
            do {
                CaptureCheckpoint.mark(captureMode + " · staging original")
                let url = try CaptureStore.newURL(shot.proxy ? "proxy" : "photo")
                try shot.data.write(to:url, options:.atomic)
                staged = url
            } catch {
                // Even if local staging fails, try importing the original bytes directly.
            }
            if !shot.proxy && singleDetail && !requested.contains("RAW") && !photo.isAutoDeferredPhotoDeliveryEnabled {
                pauseForStill()
            }
            notice(captureMode + " · saving original to Photos")
            if let staged, !shot.proxy, !singleDetail, let type = CGImageSourceCreateWithData(shot.data as CFData,nil).flatMap({ CGImageSourceGetType($0) as String? }) {
                submit(staged,originalType:type)
            } else { submit(staged, bytes:shot.data, proxy:shot.proxy) }
        }
    }

    func fileOutput(_ output:AVCaptureFileOutput,didStartRecordingTo fileURL:URL,from connections:[AVCaptureConnection]) {
        DispatchQueue.main.async { self.recording = true; self.busy = false }
    }
    func fileOutput(_ output:AVCaptureFileOutput,didFinishRecordingTo url:URL,from connections:[AVCaptureConnection],error:Error?) {
        if let error, (error as NSError).userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool != true {
            try? FileManager.default.removeItem(at:url)
            finish(error.localizedDescription); return
        }
        queue.async { self.stageMovie(url) }
    }
    private func stageMovie(_ url:URL) {
            do {
                let staged = try CaptureStore.newURL("mov")
                try FileManager.default.moveItem(at:url,to:staged)
                submit(staged)
            } catch { submit(url) }
    }
    func retrySave() {
        guard !busy, !recording, hasRecovery else { return }
        busy = true
        status = "Saving an earlier capture to Photos…"
        PHPhotoLibrary.requestAuthorization(for:.addOnly) { [self] state in
            guard state == .authorized || state == .limited else {
                finish("Enable Photos access in Settings."); return
            }
            queue.async { [self] in
                guard let url = CaptureStore.firstPending(after:retryCursor) else { finish("No pending captures."); return }
                retryCursor = url
                do {
                    if ["photo","proxy"].contains(url.pathExtension) {
                        submit(url,bytes:try Data(contentsOf:url),proxy:url.pathExtension == "proxy",retry:true)
                    } else { submit(url,retry:true) }
                } catch { finish(error.localizedDescription) }
            }
        }
    }
    // Only reached after PhotoKit confirms the original. The second transaction
    // never resubmits it, even when decoding, export or the PNG import fails.
    private func saveDetail(_ bytes:Data, entry:CaptureEntry, suffix:String) {
        let mode = entry.mode
        let confirmation = mode + " original saved to Photos"
        notice(confirmation + " · developing Detail…")
        CaptureCheckpoint.mark(mode + " · original saved, rendering Detail")
        DispatchQueue.global(qos:.userInitiated).async { [self] in
            do {
                let thumbnail = CaptureEntry.enabled ? BandPreview() : nil
                let start = ProcessInfo.processInfo.systemUptime
                let engine = Merge(thumbnail:thumbnail,onExport:{ [weak self] percent in
                    DispatchQueue.main.async { self?.exportPercent = percent }
                })
                let rendered = try autoreleasepool { try engine.developPhoto(bytes) }
                CaptureCheckpoint.log(String(format:"Detail render + PNG · %.2f s",ProcessInfo.processInfo.systemUptime-start))
                let pending: URL
                do {
                    let target = CaptureStore.directory.appendingPathComponent(entry.id.uuidString + "-Detail.png")
                    try FileManager.default.moveItem(at:rendered,to:target)
                    pending = target
                } catch {
                    // Still try PhotoKit if staging space is unavailable.
                    pending = rendered
                }
                notice("Original saved · importing Detail to Photos")
                CaptureCheckpoint.mark(mode + " · original saved, importing Detail")
                PHPhotoLibrary.shared().performChanges({
                    let options = PHAssetResourceCreationOptions()
                    options.originalFilename = entry.stem + "-Detail.png"
                    // No second PNG read is needed when the streamed preview is ready.
                    options.shouldMoveFile = thumbnail?.image != nil && pending.deletingLastPathComponent().path == CaptureStore.directory.path
                    PHAssetCreationRequest.forAsset().addResource(with:.photo,fileURL:pending,options:options)
                }) { [self] ok,error in
                    guard ok else {
                        let staged = pending.deletingLastPathComponent().path == CaptureStore.directory.path
                        if !staged { try? FileManager.default.removeItem(at:pending) }
                        finish(confirmation + (staged ? " · Detail pending, retry save" : " · Detail save failed")
                               + (error.map { " · " + $0.localizedDescription } ?? ""))
                        return
                    }
                    CaptureCheckpoint.mark(mode + " · Detail saved, building Gallery preview")
                    let combined = CaptureEntry(id:entry.id,date:entry.date,mode:mode,
                        note:entry.note + " + " + RenderLook.current.rawValue + " Detail PNG",size:entry.size,version:entry.version)
                    let preview = self.detachConfirmed(pending) ?? pending
                    defer { try? FileManager.default.removeItem(at:preview) }
                    var message = mode + " · original + Detail saved to Photos" + suffix
                    do {
                        try autoreleasepool {
                            if CaptureEntry.enabled && FileManager.default.fileExists(atPath:entry.path(".jpg").path) {
                                try FileManager.default.moveItem(at:entry.path(".jpg"),to:entry.path("-original.jpg"))
                            }
                            try combined.record(result:preview,original:nil,thumbnail:thumbnail)
                        }
                    } catch { message += " · Gallery incomplete" }
                    DispatchQueue.main.async { self.lastCapture = mode + " · " + combined.note }
                    finish(message)
                }
            } catch {
                finish(confirmation + " · Detail unavailable · " + error.localizedDescription + suffix)
            }
        }
    }

    private func detachConfirmed(_ file:URL?) -> URL? {
        guard let file else { return nil }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension(file.pathExtension)
        do { try FileManager.default.moveItem(at:file,to:tmp); return tmp }
        catch { return file }
    }

    private func submit(_ url:URL?, bytes:Data? = nil, proxy:Bool = false, burst:Bool = false,
                        retry:Bool = false, report:StackReport? = nil, reason:String? = nil, thumbnail:BandPreview? = nil, originalType:String? = nil) {
        let isMovie = url?.pathExtension == "mov"
        let pixels: String
        if proxy || isMovie { pixels = "" }
        else if let bytes { pixels = CaptureStore.dimensions(CGImageSourceCreateWithData(bytes as CFData,nil)) }
        else if let url { pixels = CaptureStore.dimensions(CGImageSourceCreateWithURL(url as CFURL,nil)) }
        else { finish("Missing capture."); return }
        let stack = (burst || retry) && url?.pathExtension == "png"
        let original = stack && url?.lastPathComponent.hasSuffix("-Detail.png") != true ? url?.deletingPathExtension().appendingPathExtension("jpg") : nil
        let keepOriginal = UserDefaults.standard.object(forKey:"photeryn.keepAnchor") as? Bool ?? true
        let source = keepOriginal ? original.flatMap { FileManager.default.fileExists(atPath:$0.path) ? $0 : nil } : nil
        let route = SaveRoute.resolve(retry:retry,proxy:proxy,movie:isMovie,burst:burst,
                                      fallback:url?.pathExtension == "jpg")
        let develop = route.needsDetail(enabled:singleDetail && !photo.isAutoDeferredPhotoDeliveryEnabled,raw:requested.contains("RAW"))
        let kind = retry ? "Recovered" : (isMovie ? "Video" : captureMode)
        let note: String
        if isMovie { note = "Video" }
        else if retry { note = url?.lastPathComponent.hasSuffix("-Detail.png") == true ? "Recovered Detail PNG" : "Recovered earlier capture" }
        else if route == .firstFrame { note = "First frame only · original JPEG" }
        else if stack { note = (detailEnabled ? RenderLook.current.rawValue : "Unstyled") + " · P3 PNG" + (source == nil ? "" : " + first JPEG") }
        else if proxy { note = requested + " · final size in Photos" }
        else { note = requested + " · original" }
        let details = note + (reason.map { "\n" + $0 } ?? "") + (report.map { "\n" + $0.note } ?? "")
        let entry = CaptureEntry(id:UUID(),date:Date(),mode:kind,note:details,size:pixels,version:CaptureEntry.buildLabel)
        let ext = bytes.flatMap { CGImageSourceCreateWithData($0 as CFData,nil) }
            .flatMap { CGImageSourceGetType($0) }.flatMap { UTType($0 as String)?.preferredFilenameExtension }
        if !isMovie { CaptureCheckpoint.mark(kind + " · saving to Photos") }
        PHPhotoLibrary.shared().performChanges({
            func options(_ suffix:String) -> PHAssetResourceCreationOptions {
                let value = PHAssetResourceCreationOptions()
                value.originalFilename = entry.stem + suffix
                return value
            }
            if let source {
                PHAssetCreationRequest.forAsset().addResource(with:.photo,fileURL:source,options:options("-Original.jpg"))
            }
            let request = PHAssetCreationRequest.forAsset()
            if let bytes {
                let label = proxy ? nil : ext.map { options("-Original." + $0) }
                request.addResource(with:proxy ? .photoProxy : .photo,data:bytes,options:label)
            } else if let url {
                let suffix = originalType.flatMap { UTType($0)?.preferredFilenameExtension }.map { "-Original." + $0 }
                let resource = options(suffix ?? ("." + url.pathExtension))
                if let originalType { resource.uniformTypeIdentifier = originalType }
                if stack && thumbnail?.image != nil { resource.shouldMoveFile = true }
                request.addResource(with:isMovie ? .video : .photo,fileURL:url,options:resource)
            }
        }) { [self] ok,error in
            if ok {
                let message = route.success(mode:kind,includesAnchor:source != nil)
                if !isMovie { CaptureCheckpoint.mark(kind + " · saved to Photos, building Gallery preview") }
                // Remove confirmed files from the retry list before optional decoding.
                let first = self.detachConfirmed(source)
                let saved = self.detachConfirmed(url)
                defer {
                    for file in [first,saved].compactMap({ $0 }) { try? FileManager.default.removeItem(at:file) }
                }
                if stack, source == nil, let original { try? FileManager.default.removeItem(at:original) }
                var suffix = pixels.isEmpty ? "" : " · \(pixels)"
                do {
                    try autoreleasepool {
                        try entry.record(result:isMovie || proxy ? nil : saved,original:first,thumbnail:thumbnail)
                    }
                } catch { suffix += " · Gallery incomplete" }
                DispatchQueue.main.async {
                    self.lastDimensions = pixels
                    self.lastCapture = kind + " · " + note
                    self.lastPreview = CaptureEntry.enabled && !isMovie && !proxy ? entry.path(".jpg") : nil
                }
                if develop, let bytes {
                    self.saveDetail(bytes, entry:entry, suffix:suffix)
                } else {
                    finish(message + (reason.map { " · " + $0 } ?? "") + (report.map { " · " + $0.summary } ?? "") + suffix)
                }
            } else if let url, url.deletingLastPathComponent().path == CaptureStore.directory.path {
                let problem = error.map { " · " + $0.localizedDescription + " (\(($0 as NSError).code))" } ?? ""
                finish(kind + (proxy ? " · proxy pending, retry now" : " · Photos save failed. Local copy pending") + problem)
            } else { finish(error?.localizedDescription ?? "Could not save this capture.") }
        }
    }
}

// All mutable state is accessed on the camera's serial session queue.
private final class FocusSweep: NSObject, AVCapturePhotoCaptureDelegate {
    private let lens: AVCaptureDevice
    private let output: AVCapturePhotoOutput
    private let queue: DispatchQueue
    private let studio: Bool
    private let size: CMVideoDimensions
    private var observer: NSObjectProtocol?
    private var cancelledByUser = false
    private var stopping: Error?
    var megapixels: Int { Int((Double(size.width) * Double(size.height) / 1e6).rounded()) }
    private let balanced: Bool
    let thumbnail = CaptureEntry.enabled ? BandPreview() : nil
    private(set) var report: StackReport?
    private(set) var fallbackReason: String?
    var bracket: [Float]?
    private var positions: [Float] = []
    private var frames: [URL] = []
    private var pending: Result<Data,Error>?
    private var ticket: Int64?
    private var ended = false
    var progress: ((Int, Int, Bool, String)->Void)?
    var done: ((Result<URL,Error>)->Void)?

    init?(_ lens: AVCaptureDevice,_ output: AVCapturePhotoOutput,_ queue: DispatchQueue, studio:Bool) {
        // Request the largest immediate size. The delivered photo may be smaller.
        func area(_ dim: CMVideoDimensions) -> Int { Int(dim.width) * Int(dim.height) }
        let maxSize = output.maxPhotoDimensions
        let valid = lens.activeFormat.supportedMaxPhotoDimensions.filter {
            $0.width <= maxSize.width && $0.height <= maxSize.height &&
            SweepPlan.supportsImmediate(area($0))
        }
        guard output.availablePhotoCodecTypes.contains(.jpeg),
              let selected = valid.max(by: { area($0) < area($1) })
        else { return nil }
        self.balanced = !studio && UserDefaults.standard.bool(forKey:"photeryn.handheld")
        self.studio = studio
        self.size = selected
        self.lens = lens
        self.output = output
        self.queue = queue
        super.init()
    }
    private func configure(_ body: ()->Void) throws {
        try lens.lockForConfiguration()
        defer { lens.unlockForConfiguration() }
        body()
    }
    func begin(_ session: AVCaptureSession, target:CGPoint, recentTap:Bool) {
        observer = NotificationCenter.default.addObserver(forName: AVCaptureSession.wasInterruptedNotification,
                                                           object: session, queue: nil) { [weak self] _ in
            self?.queue.async { [weak self] in
                self?.cancel(Problem("Camera interrupted. Please retry."))
            }
        }
        // A marked range is already defined. Preserve a settled single AF tap
        // as well. settle still verifies AE, WB and focus before locking.
        if bracket != nil || (recentTap && lens.focusMode == .locked && !lens.isAdjustingFocus) {
            settle(23)
            return
        }
        do {
            try configure {
                if lens.isFocusPointOfInterestSupported { lens.focusPointOfInterest = target }
                lens.focusMode = .continuousAutoFocus
            }
            queue.asyncAfter(deadline:.now()+0.8) { [weak self] in self?.settle(15) }
        } catch { close(error) }
    }
    func cancel() {
        cancelledByUser = true
        cancel(Problem("Capture cancelled"))
    }
    private func cancel(_ reason: Error) {
        guard !ended else { return }
        // Wait for the outstanding photo delegate to drain before re-enabling
        // the shutter. A frame timeout also releases this state.
        stopping = reason
        if ticket == nil { close(reason) }
        else { progress?(frames.count+1, positions.count, false, "Stopping capture.") }
    }
    private func settle(_ retries: Int) {
        guard !ended else { return }
        if lens.isAdjustingFocus || lens.isAdjustingExposure || lens.isAdjustingWhiteBalance {
            guard retries > 0 else {
                close(Problem("Focus didn't settle. Add light or move slightly farther away and retry.")); return
            }
            queue.asyncAfter(deadline:.now()+0.1) { [weak self] in self?.settle(retries-1) }
            return
        }
        do {
            try configure {
                if lens.isExposureModeSupported(.locked) { lens.exposureMode = .locked }
                if lens.isWhiteBalanceModeSupported(.locked) { lens.whiteBalanceMode = .locked }
            }
            let process = ProcessInfo.processInfo
            let constrained = process.isLowPowerModeEnabled || process.thermalState == .serious
            if studio {
                let requested = UserDefaults.standard.integer(forKey:"photeryn.studioCount")
                let count = [4,8,12].contains(requested) ? requested : 4
                positions = Array(repeating:lens.lensPosition,count:constrained ? 3 : count)
            } else if let bracket {
                positions = bracket
            } else {
                positions = SweepPlan(center: lens.lensPosition, exposureSeconds: lens.exposureDuration.seconds,
                                  iso: lens.iso, constrained: constrained,
                                  wide: UserDefaults.standard.bool(forKey:"photeryn.wideSweep")).positions
            }
            advance()
        } catch { close(error) }
    }
    private func advance() {
        guard ProcessInfo.processInfo.thermalState != .critical else {
            close(Problem("The phone is too warm to stack photos. Let it cool before retrying.")); return
        }
        let index = frames.count
        guard index < positions.count else { close(nil); return }
        if index > 0 {
            do {
                try Merge.checkBudget(pixels:Double(size.width) * Double(size.height), bytesPerPixel:8,
                                      available:Double(os_proc_available_memory()))
            } catch { close(error); return }
        }
        progress?(index+1, positions.count, false, "Hold still · \(index+1) of \(positions.count)")
        queue.asyncAfter(deadline:.now()+45) { [weak self] in
            guard let self, !self.ended, self.frames.count == index else { return }
            self.close(self.stopping ?? Problem("Capture timed out. Try again with more light."))
        }
        let capture: @Sendable () -> Void = { [weak self] in
            guard let self, !self.ended, self.frames.count == index else { return }
            guard self.output.connection(with:.video)?.isActive == true else {
                self.close(Problem("Camera interrupted. Please retry.")); return
            }
            let settings = AVCapturePhotoSettings(format:[AVVideoCodecKey:AVVideoCodecType.jpeg])
            settings.photoQualityPrioritization = self.balanced ? .balanced : .quality
            settings.maxPhotoDimensions = self.size
            self.ticket = settings.uniqueID
            if let reason = SubmitStill(self.output,settings,self) {
                self.ticket = nil
                self.close(Problem("Camera rejected settings · " + reason))
            }
        }
        // Studio keeps one focus position throughout the burst.
        if studio && index > 0 { capture(); return }
        do {
            try configure {
                lens.setFocusModeLocked(lensPosition:positions[index]) { [weak self] _ in
                    self?.queue.asyncAfter(deadline:.now()+0.12,execute:capture)
                }
            }
        } catch { close(error) }
    }
    func photoOutput(_ output: AVCapturePhotoOutput,didFinishProcessingPhoto shot: AVCapturePhoto,error: Error?) {
        let id = shot.resolvedSettings.uniqueID
        let bytes = shot.fileDataRepresentation()
        queue.async { [self] in
            guard !ended, ticket == id else { return }
            if let error { pending = .failure(error) }
            else if let bytes { pending = .success(bytes) }
            else { pending = .failure(Problem("No image received.")) }
        }
    }
    func photoOutput(_ output: AVCapturePhotoOutput,didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings,error: Error?) {
        queue.async { [self] in
            guard !ended, ticket == settings.uniqueID else { return }
            ticket = nil
            if let stopping { close(stopping); return }
            do {
                if let error { throw error }
                guard let pending else { throw Problem("Frame missing. Please retry.") }
                let url = frames.isEmpty ? try CaptureStore.newURL("jpg") :
                    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".jpg")
                try pending.get().write(to:url,options:.atomic)
                self.pending = nil
                frames.append(url)
                advance()
            } catch { close(error) }
        }
    }
    private func close(_ error: Error?) {
        guard !ended else { return }
        ended = true
        if let observer { NotificationCenter.default.removeObserver(observer) }
        pending = nil
        try? configure {
            lens.focusMode = .continuousAutoFocus
            if lens.isExposureModeSupported(.continuousAutoExposure) { lens.exposureMode = .continuousAutoExposure }
            if lens.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { lens.whiteBalanceMode = .continuousAutoWhiteBalance }
        }
        let inputs = frames, targets = positions
        @Sendable func cleanup() {
            for file in inputs.dropFirst() { try? FileManager.default.removeItem(at:file) }
        }
        if let error {
            cleanup()
            if let anchor = inputs.first {
                if cancelledByUser { try? FileManager.default.removeItem(at:anchor) }
                else { fallbackReason = error.localizedDescription; done?(.success(anchor)); return }
            }
            done?(.failure(error)); return
        }
        guard let anchor = inputs.first else { done?(.failure(Problem("Missing focus frame."))); return }
        CaptureCheckpoint.mark(studio ? "Studio · registration" : "Macro · registration")
        progress?(0, inputs.count, true, studio ? "Averaging exposures." : "Blending focus stack.")
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var accepted = [Int]()
            var diagnostics = ""
            let exposures = inputs.compactMap { url -> String? in
                guard let data = try? Data(contentsOf:url,options:.mappedIfSafe) else { return nil }
                let value = exposureNote(data)
                return value.isEmpty ? nil : value
            }
            let prefs = UserDefaults.standard
            let full = prefs.object(forKey:"photeryn.fullFrame") as? Bool ?? true
            let metal = prefs.bool(forKey:"photeryn.metal")
            let result = autoreleasepool {
                Result<URL,Error> {
                    let composite = try Merge(thumbnail:self.thumbnail).run(inputs, columns:0, studio:self.studio,
                                                    enhance:detailEnabled, positions:self.studio ? nil : targets,
                                                    fullFrame:full, metal:metal,
                                                    onReport:{ diagnostics = $0; CaptureCheckpoint.mark(self.studio ? "Studio · rendering" : "Macro · rendering") },
                                                    onAligned:{ accepted = $0; CaptureCheckpoint.mark(self.studio ? "Studio · fusion" : "Macro · fusion") })
                    defer { try? FileManager.default.removeItem(at:composite) }
                    let staged = anchor.deletingPathExtension().appendingPathExtension("png")
                    try FileManager.default.moveItem(at:composite,to:staged)
                    return staged
                }
            }
            cleanup()
            if let first = exposures.first {
                diagnostics += "\nFirst reported · " + first
                if Set(exposures).count > 1 { diagnostics += "\nExposure varied across burst" }
            }
            let indices = accepted, summary = diagnostics
            queue.async { [self] in
                if case .success = result {
                    report = StackReport(targets:targets, aligned:indices, studio:studio, balanced:balanced, processing:summary)
                }
                if case .failure(let error) = result, FileManager.default.fileExists(atPath:anchor.path) {
                    fallbackReason = error.localizedDescription
                    done?(.success(anchor))
                } else { done?(result) }
            }
        }
    }
}

 
// Only manual bitrate recording uses sample buffers. The session queue serializes
// start, append, interruption and finalization. Never retain a backlog of frames.
private final class RateRecorder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    let video: AVCaptureVideoDataOutput
    let audio: AVCaptureAudioDataOutput
    let writer: AVAssetWriter
    let picture: AVAssetWriterInput
    let sound: AVAssetWriterInput?
    let queue:DispatchQueue
    let done:(Result<URL,Error>)->Void
    var startTime:CMTime?
    var closed = false
    var dropped = 0
    let profile:MovieProfile
    init(video:AVCaptureVideoDataOutput,audio:AVCaptureAudioDataOutput,profile:MovieProfile,codec:String,
         rate:Int,angle:CGFloat,queue:DispatchQueue,done:@escaping(Result<URL,Error>)->Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mov")
        let writer = try AVAssetWriter(outputURL:url,fileType:.mov)
        let type:AVVideoCodecType = codec == "HEVC" ? .hevc : .h264
        let settings:[String:Any] = [AVVideoCodecKey:type,AVVideoWidthKey:Int(profile.width),
            AVVideoHeightKey:Int(profile.height),AVVideoCompressionPropertiesKey:[
                AVVideoAverageBitRateKey:rate*1_000_000, AVVideoExpectedSourceFrameRateKey:Int(profile.fps)]]
        guard video.availableVideoCodecTypesForAssetWriter(writingTo:.mov).contains(type),
              writer.canApply(outputSettings:settings,forMediaType:.video) else { throw Problem("Unsupported video rate.") }
        let input = AVAssetWriterInput(mediaType:.video,outputSettings:settings)
        input.expectsMediaDataInRealTime = true
        input.transform = CGAffineTransform(rotationAngle:angle * .pi / 180)
        guard writer.canAdd(input) else { throw Problem("Video encoder unavailable.") }
        writer.add(input)
        var mic:AVAssetWriterInput?
        if audio.connection(with:.audio) != nil {
            guard let opts = audio.recommendedAudioSettingsForAssetWriter(writingTo:.mov),
                  writer.canApply(outputSettings:opts,forMediaType:.audio) else { throw Problem("Audio settings unavailable.") }
            let track = AVAssetWriterInput(mediaType:.audio,outputSettings:opts)
            track.expectsMediaDataInRealTime = true
            guard writer.canAdd(track) else { throw Problem("Audio encoder unavailable.") }
            writer.add(track)
            mic = track
        }
        self.profile = profile
        self.writer = writer
        self.video = video
        self.audio = audio
        self.picture = input
        self.sound = mic
        self.done = done
        self.queue = queue
        super.init()
        guard writer.startWriting() else { throw writer.error ?? Problem("Recording unavailable.") }
    }
    func start() {
        video.setSampleBufferDelegate(self,queue:queue)
        if sound != nil { audio.setSampleBufferDelegate(self,queue:queue) }
        queue.asyncAfter(deadline:.now()+5) { [weak self] in
            if self?.startTime == nil { self?.stop() }
        }
    }
    func captureOutput(_ output:AVCaptureOutput,didDrop sampleBuffer:CMSampleBuffer,from connection:AVCaptureConnection) {
        dropped += 1
    }
    func captureOutput(_ output:AVCaptureOutput,didOutput buffer:CMSampleBuffer,from connection:AVCaptureConnection) {
        guard !closed, CMSampleBufferDataIsReady(buffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
        guard pts.isNumeric else { return }
        if startTime == nil {
            guard output === video, let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
            guard CVPixelBufferGetWidth(pixels) == Int(profile.width),
                  CVPixelBufferGetHeight(pixels) == Int(profile.height) else {
                stop(Problem("Video dimensions changed. Use automatic bitrate.")); return
            }
            writer.startSession(atSourceTime:pts)
            startTime = pts
        }
        guard let startTime, pts >= startTime, let input = output === video ? picture : sound else { return }
        guard writer.status == .writing else { stop(); return }
        if !input.isReadyForMoreMediaData { dropped += 1; return }
        if !input.append(buffer) { stop(writer.error ?? Problem("Recording interrupted.")) }
    }
    func stop(_ failure:Error? = nil) {
        guard !closed else { return }
        closed = true
        video.setSampleBufferDelegate(nil,queue:nil)
        audio.setSampleBufferDelegate(nil,queue:nil)
        CaptureCheckpoint.log("Video · dropped samples \(dropped)")
        guard failure == nil, startTime != nil, writer.status == .writing else {
            let problem = failure ?? writer.error ?? Problem("No video frames received.")
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at:writer.outputURL)
            done(.failure(problem))
            return
        }
        picture.markAsFinished()
        sound?.markAsFinished()
        writer.finishWriting { [self] in
            if writer.status == .completed { done(.success(writer.outputURL)) }
            else { done(.failure(writer.error ?? Problem("Video could not be finalized."))) }
        }
    }
}

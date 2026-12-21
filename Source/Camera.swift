import AVFoundation
import Photos
import SwiftUI

final class Camera: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, AVCaptureFileOutputRecordingDelegate {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label:"luma.capture")
    private let photo = AVCapturePhotoOutput()
    private let movie = AVCaptureMovieFileOutput()
    private var device: AVCaptureDevice?
    private var rawType: OSType?
    private var sweep: FocusSweep?
    @Published private(set) var macroTotal = 0
    @Published private(set) var macroStep = 0
    @Published private(set) var macroBlending = false
    @Published private(set) var canCancelMacro = false
    @Published private(set) var macroMegapixels = 0
    private var permissionRequest: UUID?

    // Called from the view on the main queue. Never start a stale request
    // after the user cancels while the Photos prompt is still up.
    func automaticMacro() {
        guard ready, !busy, !video else { return }
        let id = UUID()
        permissionRequest = id
        canCancelMacro = true
        busy = true
        status = "Hold still • settling focus"
        PHPhotoLibrary.requestAuthorization(for:.addOnly) { [self] auth in
            DispatchQueue.main.async { [self] in
                guard permissionRequest == id else { return }
                permissionRequest = nil
                guard auth == .authorized || auth == .limited else {
                    finish("Enable Photos access to save the stack."); return
                }
                queue.async { self.beginMacro() }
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

    private func beginMacro() {
        guard session.isRunning, !session.isInterrupted,
              photo.connection(with:.video)?.isActive == true else {
            finish("Camera interrupted. Reopen the camera and try again."); return
        }
        guard let d = device, d.position == .back, d.deviceType == .builtInUltraWideCamera,
              d.isLockingFocusWithCustomLensPositionSupported, d.isFocusModeSupported(.locked),
              d.isFocusModeSupported(.continuousAutoFocus) else {
            finish("Automatic macro focus unavailable on this lens."); return
        }
        guard let job = FocusSweep(d,photo,queue) else {
            finish("No suitable JPEG size for a macro stack on this lens."); return
        }
        sweep = job
        let megapixels = job.megapixels
        job.progress = { [weak self] step, total, blending, text in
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
            guard let self else {
                if case .success(let url) = result { try? FileManager.default.removeItem(at:url) }
                return
            }
            self.sweep = nil
            switch result {
            case .failure(let error): self.finish(error.localizedDescription)
            case .success(let url):
                self.notice("Saving macro to Photos…")
                PHPhotoLibrary.shared().performChanges({
                    PHAssetCreationRequest.forAsset().addResource(with:.photo,fileURL:url,options:nil)
                }) { ok,error in
                    try? FileManager.default.removeItem(at:url)
                    self.finish(ok ? "Macro stack saved to Photos" : error?.localizedDescription ?? "Save failed")
                }
            }
        }
        job.begin(session)
    }
    @Published var status = "Starting camera…"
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

    func notice(_ s:String) { DispatchQueue.main.async { self.status = s } }
    func start() {
        AVCaptureDevice.requestAccess(for:.video) { ok in
            guard ok else { self.notice("Enable Camera access in Settings. Merge is available offline."); return }
            let list = AVCaptureDevice.DiscoverySession(deviceTypes:[.builtInWideAngleCamera,.builtInUltraWideCamera,.builtInTelephotoCamera],mediaType:.video,position:.unspecified).devices
            DispatchQueue.main.async {
                self.lenses = list
                if let d = list.first(where:{$0.position == .back && $0.deviceType == .builtInWideAngleCamera}) ?? list.first {
                    self.configure(d,false)
                } else { self.status = "No camera detected. Open Merge to import photos." }
            }
        }
    }
    func configure(_ d:AVCaptureDevice,_ filming:Bool) {
        guard !busy, !recording else { return }
        ready = false
        status = "Preparing…"
        if filming && AVCaptureDevice.authorizationStatus(for:.audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for:.audio) { _ in DispatchQueue.main.async { self.configure(d,true) } }
            return
        }
        queue.async { [self] in
            session.beginConfiguration()
            session.outputs.forEach { session.removeOutput($0) }
            session.inputs.forEach { session.removeInput($0) }
            session.sessionPreset = .high
            let output: AVCaptureOutput = filming ? movie : photo
            guard let input = try? AVCaptureDeviceInput(device:d),session.canAddInput(input) else {
                session.commitConfiguration(); notice("Camera unavailable."); return
            }
            session.addInput(input)
            if filming, AVCaptureDevice.authorizationStatus(for:.audio) == .authorized,
               let mic = AVCaptureDevice.default(for:.audio),let audio = try? AVCaptureDeviceInput(device:mic),session.canAddInput(audio) { session.addInput(audio) }
            guard session.canAddOutput(output) else { session.commitConfiguration(); notice("Mode unavailable."); return }
            session.addOutput(output)
            if filming {
                if session.canSetSessionPreset(.hd4K3840x2160) { session.sessionPreset = .hd4K3840x2160 }
            } else {
                if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
                photo.maxPhotoQualityPrioritization = .quality
                if let size = d.activeFormat.supportedMaxPhotoDimensions.max(by: { $0.width*$0.height < $1.width*$1.height }) {
                    photo.maxPhotoDimensions = size
                }
            }
            session.commitConfiguration()
            if let c = output.connection(with:.video),c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
            if !session.isRunning { session.startRunning() }
            device = d
            reset()
            var types = ["JPEG"], lights = ["Off"]
            var label = session.sessionPreset == .hd4K3840x2160 ? "4K" : "HD"
            if !filming {
                if photo.availablePhotoCodecTypes.contains(.hevc) { types.append("HEIF") }
                if photo.isAppleProRAWSupported { photo.isAppleProRAWEnabled = true }
                rawType = photo.availableRawPhotoPixelFormatTypes.first(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }) ?? photo.availableRawPhotoPixelFormatTypes.first
                if let t = rawType { types.append(AVCapturePhotoOutput.isAppleProRAWPixelFormat(t) ? "ProRAW" : "RAW") }
                if photo.supportedFlashModes.contains(.auto) { lights.append("Auto") }
                if photo.supportedFlashModes.contains(.on) { lights.append("On") }
                let size = photo.maxPhotoDimensions
                label = "≤ \(Int((Double(size.width)*Double(size.height)/1e6).rounded())) MP"
            } else if movie.connection(with:.audio) == nil { label += " • Silent" }
            var limits = ["Zoom":1.0...Double(min(10,d.activeFormat.videoMaxZoomFactor))]
            if d.isExposureModeSupported(.continuousAutoExposure) { limits["EV"] = Double(d.minExposureTargetBias)...Double(d.maxExposureTargetBias) }
            if d.isFocusModeSupported(.locked) && d.isLockingFocusWithCustomLensPositionSupported { limits["Focus"] = 0...1 }
            if d.isExposureModeSupported(.custom) {
                limits["ISO"] = Double(d.activeFormat.minISO)...Double(d.activeFormat.maxISO)
                limits["Time"] = log2(d.activeFormat.minExposureDuration.seconds)...log2(d.activeFormat.maxExposureDuration.seconds)
            }
            if d.isLockingWhiteBalanceWithCustomDeviceGainsSupported && d.isWhiteBalanceModeSupported(.locked) { limits["WB"] = 2500...9000 }
            let defaults = ["Zoom":1.0,"EV":0,"Focus":Double(d.lensPosition),"ISO":Double(d.iso),"Time":log2(max(0.000001,d.exposureDuration.seconds)),"WB":5000]
            DispatchQueue.main.async { [self] in
                formats = types; flashes = lights; maximum = label; ranges = limits; values = defaults
                selected = d.uniqueID; video = filming; ready = true; status = ""
            }
        }
    }
    private func locked(_ action:(AVCaptureDevice)->Void) {
        guard let d = device else { return }
        do { try d.lockForConfiguration(); defer { d.unlockForConfiguration() }; action(d) }
        catch { notice(error.localizedDescription) }
    }
    private func reset() {
        locked { d in
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
            if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
            if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { d.whiteBalanceMode = .continuousAutoWhiteBalance }
            d.setExposureTargetBias(0,completionHandler:nil)
            d.videoZoomFactor = 1
        }
    }
    func tap(_ point:CGPoint) {
        guard ready, !busy else { return }
        queue.async { self.locked { d in
            if d.isFocusPointOfInterestSupported && d.isFocusModeSupported(.autoFocus) { d.focusPointOfInterest = point; d.focusMode = .autoFocus }
            if d.isExposurePointOfInterestSupported && d.isExposureModeSupported(.autoExpose) { d.exposurePointOfInterest = point; d.exposureMode = .autoExpose }
        }}
    }
    func adjust(_ key:String,_ v:Double) {
        guard ready, !busy, let limit = ranges[key], limit.contains(v) else { return }
        values[key] = v
        queue.async { self.locked { d in
            switch key {
            case "Focus": d.setFocusModeLocked(lensPosition:Float(v),completionHandler:nil)
            case "Zoom": d.videoZoomFactor = CGFloat(v)
            case "EV":
                d.exposureMode = .continuousAutoExposure
                d.setExposureTargetBias(Float(v),completionHandler:nil)
            case "ISO","Time":
                let time = CMTime(seconds:key == "Time" ? pow(2,v) : d.exposureDuration.seconds,preferredTimescale:1_000_000_000)
                let duration = CMTimeMaximum(d.activeFormat.minExposureDuration,CMTimeMinimum(time,d.activeFormat.maxExposureDuration))
                d.setExposureModeCustom(duration:key == "Time" ? duration : AVCaptureDevice.currentExposureDuration,iso:key == "ISO" ? Float(v) : AVCaptureDevice.currentISO,completionHandler:nil)
            case "WB":
                var g = d.deviceWhiteBalanceGains(for:.init(temperature:Float(v),tint:0))
                func limit(_ x:Float)->Float { min(d.maxWhiteBalanceGain,max(1,x)) }
                g.redGain = limit(g.redGain); g.greenGain = limit(g.greenGain); g.blueGain = limit(g.blueGain)
                d.setWhiteBalanceModeLocked(with:g,completionHandler:nil)
            default: break
            }
        }}
    }
    func shoot(_ format:String,_ flash:String) {
        guard ready && !busy else { return }
        busy = true; status = ""
        let filming = video
        queue.async { [self] in
            if filming {
                if movie.isRecording { movie.stopRecording() }
                else {
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mov")
                    movie.startRecording(to:url,recordingDelegate:self)
                }
                return
            }
            let s: AVCapturePhotoSettings
            if format.contains("RAW"),let t = rawType {
                s = AVCapturePhotoSettings(rawPixelFormatType:t)
                s.photoQualityPrioritization = .speed
            } else {
                s = AVCapturePhotoSettings(format:[AVVideoCodecKey:format == "HEIF" ? AVVideoCodecType.hevc : AVVideoCodecType.jpeg])
                s.maxPhotoDimensions = photo.maxPhotoDimensions
                s.photoQualityPrioritization = .quality
                s.flashMode = flash == "On" ? .on : (flash == "Auto" ? .auto : .off)
            }
            photo.capturePhoto(with:s,delegate:self)
        }
    }
    func finish(_ text:String) {
        DispatchQueue.main.async { [self] in
            macroStep = 0; macroTotal = 0; macroBlending = false
            canCancelMacro = false; macroMegapixels = 0
            status = text; busy = false; recording = false
        }
    }
    func photoOutput(_ output:AVCapturePhotoOutput,didFinishProcessingPhoto shot:AVCapturePhoto,error:Error?) {
        guard let data = shot.fileDataRepresentation(),error == nil else { finish(error?.localizedDescription ?? "Capture failed"); return }
        save(data,nil)
    }
    func photoOutput(_ output:AVCapturePhotoOutput,didFinishCaptureFor resolvedSettings:AVCaptureResolvedPhotoSettings,error:Error?) {
        if let error { finish(error.localizedDescription) }
    }
    func fileOutput(_ output:AVCaptureFileOutput,didStartRecordingTo fileURL:URL,from connections:[AVCaptureConnection]) {
        DispatchQueue.main.async { self.recording = true; self.busy = false }
    }
    func fileOutput(_ output:AVCaptureFileOutput,didFinishRecordingTo url:URL,from connections:[AVCaptureConnection],error:Error?) {
        if let error { finish(error.localizedDescription) } else { save(nil,url) }
    }
    func save(_ data:Data?,_ url:URL?) {
        PHPhotoLibrary.requestAuthorization(for:.addOnly) { state in
            guard state == .authorized || state == .limited else { self.finish("Unsaved. Enable Photos access in Settings."); return }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                if let data { request.addResource(with:.photo,data:data,options:nil) }
                if let url { request.addResource(with:.video,fileURL:url,options:nil) }
            }) { ok,err in
                if ok,let url { try? FileManager.default.removeItem(at:url) }
                self.finish(ok ? "Saved to Photos" : err?.localizedDescription ?? "Save failed")
            }
        }
    }
}

// All mutable state is accessed on the camera's serial session queue.
private final class FocusSweep: NSObject, AVCapturePhotoCaptureDelegate {
    private let lens: AVCaptureDevice
    private let output: AVCapturePhotoOutput
    private let queue: DispatchQueue
    private let size: CMVideoDimensions
    private var observer: NSObjectProtocol?
    private var stopping: Error?
    var megapixels: Int { Int((Double(size.width) * Double(size.height) / 1e6).rounded()) }
    private var positions: [Float] = []
    private var frames: [URL] = []
    private var pending: Result<Data,Error>?
    private var ticket: Int64?
    private var ended = false
    var progress: ((Int, Int, Bool, String)->Void)?
    var done: ((Result<URL,Error>)->Void)?

    init?(_ lens: AVCaptureDevice,_ output: AVCapturePhotoOutput,_ queue: DispatchQueue) {
        // A format can advertise several capture sizes. Never silently allocate
        // seven full 48 MP frames because the 12 MP option is unavailable.
        func area(_ dim: CMVideoDimensions) -> Int { Int(dim.width) * Int(dim.height) }
        let maxSize = output.maxPhotoDimensions
        let valid = lens.activeFormat.supportedMaxPhotoDimensions.filter {
            $0.width <= maxSize.width && $0.height <= maxSize.height &&
            area($0) > 0 && area($0) <= 16_000_000
        }
        guard output.availablePhotoCodecTypes.contains(.jpeg),
              let selected = valid.min(by: { abs(area($0)-12_000_000) < abs(area($1)-12_000_000) })
        else { return nil }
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
    func begin(_ session: AVCaptureSession) {
        observer = NotificationCenter.default.addObserver(forName: AVCaptureSession.wasInterruptedNotification,
                                                           object: session, queue: nil) { [weak self] _ in
            self?.queue.async { [weak self] in
                self?.cancel(Problem("Camera interrupted. Please retry."))
            }
        }
        do {
            try configure {
                if lens.isFocusPointOfInterestSupported { lens.focusPointOfInterest = CGPoint(x:0.5,y:0.5) }
                lens.focusMode = .continuousAutoFocus
            }
            queue.asyncAfter(deadline:.now()+0.8) { [weak self] in self?.settle(15) }
        } catch { close(error) }
    }
    func cancel(_ reason: Error = Problem("Capture cancelled")) {
        guard !ended else { return }
        // Wait for the outstanding photo delegate to drain before re-enabling
        // the shutter. A frame timeout also releases this state.
        stopping = reason
        if ticket == nil { close(reason) }
        else { progress?(frames.count+1, positions.count, false, "Stopping capture…") }
    }
    private func settle(_ retries: Int) {
        guard !ended else { return }
        if lens.isAdjustingFocus || lens.isAdjustingExposure || lens.isAdjustingWhiteBalance {
            guard retries > 0 else {
                close(Problem("Focus didn’t settle. Add light or move slightly farther away and retry.")); return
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
            let constrained = process.isLowPowerModeEnabled || process.thermalState == .serious ||
                process.physicalMemory < 6_000_000_000
            positions = SweepPlan(center: lens.lensPosition, exposureSeconds: lens.exposureDuration.seconds,
                                  iso: lens.iso, constrained: constrained,
                                  framePixels: Int(size.width) * Int(size.height)).positions
            advance()
        } catch { close(error) }
    }
    private func advance() {
        guard ProcessInfo.processInfo.thermalState != .critical else {
            close(Problem("The phone is too warm to stack photos. Let it cool before retrying.")); return
        }
        let index = frames.count
        guard index < positions.count else { close(nil); return }
        progress?(index+1, positions.count, false, "Hold still • \(index+1) of \(positions.count)")
        queue.asyncAfter(deadline:.now()+15) { [weak self] in
            guard let self, !self.ended, self.frames.count == index else { return }
            self.close(self.stopping ?? Problem("Capture timed out. Try again with more light."))
        }
        do {
            try configure {
                lens.setFocusModeLocked(lensPosition:positions[index]) { [weak self] _ in
                    self?.queue.asyncAfter(deadline:.now()+0.12) { [weak self] in
                        guard let self, !self.ended, self.frames.count == index else { return }
                        guard self.output.connection(with:.video)?.isActive == true else {
                            self.close(Problem("Camera interrupted. Please retry.")); return
                        }
                        let settings = AVCapturePhotoSettings(format:[AVVideoCodecKey:AVVideoCodecType.jpeg])
                        settings.photoQualityPrioritization = .balanced
                        settings.maxPhotoDimensions = self.size
                        self.ticket = settings.uniqueID
                        self.output.capturePhoto(with:settings,delegate:self)
                    }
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
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".jpg")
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
        let inputs = frames
        @Sendable func cleanup() { for file in inputs { try? FileManager.default.removeItem(at:file) } }
        if let error { cleanup(); done?(.failure(error)); return }
        progress?(0, inputs.count, true, "Blending focus stack…")
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let result = autoreleasepool {
                Result { try Merge().run(inputs, columns: 0) }
            }
            cleanup()
            queue.async { [self] in done?(result) }
        }
    }
}

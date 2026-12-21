import SwiftUI
import ImageIO
import PhotosUI
import Photos
import AVFoundation
import UIKit

@main struct Luma: App {
    var body: some Scene {
        WindowGroup {
            Finder()
                .preferredColorScheme(.dark)
                .tint(.yellow)
        }
    }
}

final class LensView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    var focus: ((CGPoint) -> Void)?

    @objc func tapped(_ gesture: UITapGestureRecognizer) {
        let p = gesture.location(in: self)
        let interest = preview.captureDevicePointConverted(fromLayerPoint: p)
        guard (0...1).contains(interest.x), (0...1).contains(interest.y) else { return }
        focus?(interest)
        let box = UIView(frame: CGRect(x: p.x-32, y: p.y-32, width: 64, height: 64))
        box.layer.borderColor = UIColor.systemYellow.cgColor
        box.layer.borderWidth = 1.5
        box.layer.cornerRadius = 7
        box.isUserInteractionEnabled = false
        addSubview(box)
        UIView.animate(withDuration: 0.3, delay: 0.65, options: [], animations: {
            box.alpha = 0
        }, completion: { _ in box.removeFromSuperview() })
    }
}

struct Preview: UIViewRepresentable {
    let camera: Camera

    func makeUIView(context: Context) -> LensView {
        let v = LensView()
        v.preview.session = camera.session
        v.preview.videoGravity = .resizeAspect
        v.focus = camera.tap
        v.addGestureRecognizer(UITapGestureRecognizer(target: v, action: #selector(LensView.tapped(_:))))
        return v
    }

    func updateUIView(_ view: LensView, context: Context) {}
}

private struct CompositionGuides: View {
    let grid: Bool
    let macro: Bool

    var body: some View {
        Canvas { context, size in
            if grid {
                var p = Path()
                for fraction: CGFloat in [1.0/3.0, 2.0/3.0] {
                    p.move(to: CGPoint(x: size.width * fraction, y: 0))
                    p.addLine(to: CGPoint(x: size.width * fraction, y: size.height))
                    p.move(to: CGPoint(x: 0, y: size.height * fraction))
                    p.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
                }
                context.stroke(p, with: .color(.white.opacity(0.36)), lineWidth: 0.65)
            }
            if macro {
                let half = min(size.width, size.height) * 0.145
                var target = Path()
                for dx: CGFloat in [-1, 1] {
                    for dy: CGFloat in [-1, 1] {
                        let x = size.width / 2 + dx * half
                        let y = size.height / 2 + dy * half
                        target.move(to: CGPoint(x: x - dx * 16, y: y))
                        target.addLine(to: CGPoint(x: x, y: y))
                        target.addLine(to: CGPoint(x: x, y: y - dy * 16))
                    }
                }
                context.stroke(target, with: .color(.black.opacity(0.5)), lineWidth: 3)
                context.stroke(target, with: .color(.yellow), lineWidth: 1.5)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct Finder: View {
    @StateObject private var cam = Camera()
    @Environment(\.scenePhase) private var scenePhase
    @State private var macro = false
    @State private var key = "Zoom"
    @State private var format = "JPEG"
    @State private var flash = "Off"
    @State private var grid = true
    @State private var lab = false
    @State private var delay = 0
    @State private var remaining = 0
    @State private var timer: Task<Void, Never>?
    @State private var started: Date?

    private var frozen: Bool { !cam.ready || cam.busy || cam.recording || remaining > 0 }
    private var selected: AVCaptureDevice? { cam.lenses.first { $0.uniqueID == cam.selected } }
    private var mainLens: AVCaptureDevice? {
        cam.lenses.first { $0.position == .back && $0.deviceType == .builtInWideAngleCamera }
    }
    private var ultra: AVCaptureDevice? {
        cam.lenses.first { $0.position == .back && $0.deviceType == .builtInUltraWideCamera }
    }
    private var needsSettings: Bool {
        AVCaptureDevice.authorizationStatus(for: .video) == .denied ||
        PHPhotoLibrary.authorizationStatus(for: .addOnly) == .denied
    }

    private func change(_ device: AVCaptureDevice, video: Bool = false, autoMacro: Bool = false) {
        macro = autoMacro
        format = "JPEG"
        flash = "Off"
        key = "Zoom"
        if autoMacro || video { delay = 0 }
        cam.configure(device, video)
    }

    private func label(_ device: AVCaptureDevice) -> String {
        if device.position == .front { return "Front" }
        switch device.deviceType {
        case .builtInUltraWideCamera: return "0.5×"
        case .builtInTelephotoCamera: return "Tele"
        default: return "1×"
        }
    }

    private var bar: some View {
        HStack(spacing: 6) {
            Text("LUMA").tracking(3).bold()
            Spacer(minLength: 2)
            if macro {
                Text("Ultra Wide").font(.caption.weight(.medium))
                Text("PNG").font(.caption.monospaced()).foregroundStyle(.yellow)
            } else {
                Text(cam.maximum).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if !cam.video {
                    Menu(format) {
                        ForEach(cam.formats, id: \.self) { f in
                            Button(f) { format = f }
                        }
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Format, \(format)")
                    Menu {
                        Picker("Flash", selection: $flash) {
                            ForEach(cam.flashes, id: \.self) { Text($0) }
                        }.disabled(format.contains("RAW"))
                        Picker("Timer", selection: $delay) {
                            ForEach([0, 3, 10], id: \.self) { Text($0 == 0 ? "Off" : "\($0) s") }
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .frame(width: 44, height: 44)
                            .foregroundStyle(delay != 0 || (flash != "Off" && !format.contains("RAW")) ? Color.yellow : .white)
                    }.accessibilityLabel("Flash and timer")
                }
            }
            Button { grid.toggle() } label: {
                Image(systemName: "grid")
                    .frame(width: 44, height: 44)
                    .foregroundStyle(grid ? Color.yellow : .white)
            }
            .accessibilityLabel("Composition grid")
            .accessibilityValue(grid ? "On" : "Off")
        }
        .disabled(frozen)
        .font(.subheadline)
        .minimumScaleFactor(0.72)
        .lineLimit(1)
    }

    private var optics: some View {
        HStack(spacing: 4) {
            ForEach(cam.lenses, id: \.uniqueID) { d in
                let chosen = d.uniqueID == cam.selected
                Button { change(d, video: cam.video) } label: {
                    Text(label(d)).font(.caption.bold())
                        .frame(minWidth: 44, minHeight: 34)
                        .padding(.horizontal, 4)
                        .foregroundStyle(chosen ? Color.black : .white)
                        .background(chosen ? Color.yellow : .clear, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(d.localizedName)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .padding(.horizontal, 5)
        .background(.black.opacity(0.72), in: Capsule())
        .disabled(frozen)
    }

    private var mode: String { macro ? "Auto Macro" : cam.video ? "Video" : "Photo" }

    private var modes: some View {
        HStack(spacing: 0) {
            ForEach(["Photo", "Auto Macro", "Video"], id: \.self) { item in
                let active = mode == item
                Button {
                    guard !active else { return }
                    if item == "Auto Macro" {
                        if let ultra { change(ultra, autoMacro: true) }
                    } else if let lens = (macro ? (mainLens ?? selected) : selected) {
                        change(lens, video: item == "Video")
                    }
                } label: {
                    Text(item)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(active ? Color.yellow : .white)
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(active ? Color.yellow.opacity(0.14) : .clear, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityAddTraits(active ? .isSelected : [])
                .disabled((item == "Auto Macro" && ultra == nil) || frozen)
            }
        }
    }

    private func value(_ x: Double) -> String {
        guard x.isFinite else { return "Auto" }
        switch key {
        case "WB": return "\(Int(x.rounded())) K"
        case "ISO": return "\(Int(x.rounded()))"
        case "Time": return x < 0 ? "1/\(Int(pow(2,-x).rounded()))s" : String(format: "%.2fs", pow(2,x))
        case "Zoom": return String(format: "%.1f×",x)
        case "EV": return String(format: "%+.1f",x)
        default: return String(format: "%.2f",x)
        }
    }

    private func name(_ setting: String) -> String {
        switch setting {
        case "Time": return "Shutter speed"
        case "EV": return "Exposure compensation"
        case "WB": return "White balance"
        default: return setting
        }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(["Zoom", "EV", "ISO", "Time", "WB", "Focus"], id: \.self) { k in
                    if cam.ranges[k] != nil {
                        Button {
                            key = k
                        } label: {
                            Text(k)
                                .foregroundStyle(key == k ? Color.yellow : .secondary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(name(k))
                        .accessibilityAddTraits(key == k ? .isSelected : [])
                    }
                }
                Button("Auto") {
                    if let selected { change(selected, video: cam.video) }
                }
                .frame(minWidth: 44, minHeight: 44)
                .disabled(frozen)
                .accessibilityLabel("Reset manual controls")
            }
            .font(.caption.weight(.semibold))
            .lineLimit(1).minimumScaleFactor(0.7)
            if let range = cam.ranges[key], range.lowerBound < range.upperBound {
                let current = min(range.upperBound, max(range.lowerBound, cam.values[key] ?? range.lowerBound))
                HStack {
                    Slider(value: Binding(get: { current }, set: { cam.adjust(key,$0) }), in: range)
                        .accessibilityLabel(name(key))
                        .accessibilityValue(value(current))
                    Text(value(current)).font(.subheadline.monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.7).frame(width: 86)
                }.padding(.horizontal, 6)
            }
        }
        .disabled(!cam.ready || cam.busy || remaining > 0)
    }

    private var macroPanel: some View {
        VStack(spacing: 8) {
            if cam.busy {
                if cam.macroTotal > 0 {
                    HStack(spacing: 5) {
                        ForEach(0..<cam.macroTotal, id: \.self) { index in
                            Capsule().fill(index < cam.macroStep || cam.macroBlending ? Color.yellow : Color.white.opacity(0.23))
                                .frame(height: 4)
                        }
                    }.padding(.horizontal, 24).accessibilityHidden(true)
                }
                HStack(spacing: 8) {
                    if cam.macroStep == 0 || cam.macroBlending {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                    }
                    Text(cam.status).font(.subheadline.weight(.semibold))
                        .monospacedDigit().multilineTextAlignment(.center)
                }
                if cam.macroTotal > 0 && cam.macroMegapixels > 0 {
                    Text("\(cam.macroTotal) focus planes  ·  \(cam.macroMegapixels) MP target")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Center a still subject").font(.headline)
                Text("Press once and hold steady until blending starts.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity)
    }

    private var status: some View {
        VStack(spacing: 0) {
            Text(cam.status)
                .font(.callout.weight(.medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12).padding(.vertical, 9)
            if needsSettings {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }.frame(minHeight: 44)
            } else if !cam.ready, let mainLens, cam.status.hasSuffix("unavailable.") {
                Button("Retry with main camera") { change(mainLens) }.frame(minHeight: 44)
            }
        }
        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 16))
        .padding(8)
    }

    private var viewfinder: some View {
        ZStack {
            Preview(camera: cam)
                .allowsHitTesting(!frozen && !macro)
                .accessibilityLabel("Camera preview")
                .overlay {
                    CompositionGuides(grid: grid, macro: macro)
                        .aspectRatio(cam.video ? 9.0/16.0 : 3.0/4.0, contentMode: .fit)
                }
                .clipped()
            if remaining > 0 {
                Text("\(remaining)").font(.system(size: 86, weight: .thin))
                    .shadow(radius: 8).monospacedDigit()
            } else if !cam.status.isEmpty && !(macro && cam.busy) {
                status.frame(maxHeight: .infinity, alignment: cam.ready ? .top : .center)
            } else if let started, cam.recording {
                Text(started, style: .timer).font(.headline.monospacedDigit())
                    .padding(.horizontal, 16).padding(.vertical, 6)
                    .background(.red, in: Capsule())
                    .padding(.top, 10)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            if !macro && cam.ready && remaining == 0 {
                optics.padding(.bottom, 10).frame(maxHeight: .infinity, alignment: .bottom)
            }
        }.clipped()
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
        remaining = 0
    }

    private func trigger() {
        if cam.canCancelMacro { cam.cancelMacro(); return }
        if remaining > 0 { cancelTimer(); return }
        guard cam.ready && !cam.busy else { return }
        if macro { cam.automaticMacro(); return }
        guard !cam.video && delay > 0 else { cam.shoot(format, flash); return }
        remaining = delay
        timer = Task { @MainActor in
            while remaining > 0 {
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
                guard !Task.isCancelled else { return }
                remaining -= 1
            }
            guard scenePhase == .active else { return }
            cam.shoot(format, flash)
            timer = nil
        }
    }

    private var shutterLabel: String {
        if cam.canCancelMacro { return "Cancel macro capture" }
        if remaining > 0 { return "Cancel timer" }
        if cam.recording { return "Stop recording" }
        if cam.video { return "Start recording" }
        return macro ? "Capture automatic focus stack" : "Take photo"
    }

    private var shutter: some View {
        let cancel = cam.canCancelMacro || remaining > 0
        return ZStack {
            HStack {
                Button { lab = true } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "square.stack.3d.up").font(.title3)
                        Text("Merge").font(.caption)
                    }.frame(minWidth: 56, minHeight: 56)
                }
                .accessibilityLabel("Open Merge Lab")
                .disabled(cam.busy || cam.recording || remaining > 0)
                Spacer()
                if cancel {
                    Button("Cancel", action: trigger).font(.subheadline.bold()).frame(minHeight: 44)
                } else if !macro, let opposite = cam.lenses.first(where: {
                    $0.position != selected?.position && $0.deviceType == .builtInWideAngleCamera
                }) {
                    Button { change(opposite, video: cam.video) } label: {
                        Image(systemName: "arrow.triangle.2.circlepath.camera")
                            .font(.title2).frame(width: 56, height: 56)
                    }.disabled(frozen).accessibilityLabel("Switch front and rear camera")
                }
            }
            Button(action: trigger) {
                ZStack {
                    Circle().stroke(.white, lineWidth: 3)
                    if cancel {
                        Image(systemName: "xmark").font(.title2.weight(.medium))
                    } else if cam.busy && !cam.recording {
                        ProgressView().tint(.white)
                    } else {
                        RoundedRectangle(cornerRadius: cam.recording ? 7 : 32)
                            .fill(cam.video ? Color.red : .white)
                            .frame(width: cam.recording ? 32 : 62, height: cam.recording ? 32 : 62)
                    }
                }
                .frame(width: 76, height: 76)
                .contentShape(Circle())
            }
            .disabled(!cancel && (!cam.ready || cam.busy))
            .accessibilityLabel(shutterLabel)
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            bar.padding(.horizontal, 16)
            viewfinder.frame(maxWidth: .infinity, maxHeight: .infinity)
            modes.padding(.horizontal, 12)
            Group {
                if macro { macroPanel }
                else { controls }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 82)
            .layoutPriority(1)
            shutter.padding(.horizontal, 24).padding(.vertical, 6)
        }
        .background(.black)
        .sheet(isPresented: $lab) { Lab() }
        .onAppear { if cam.lenses.isEmpty { cam.start() } }
        .onChange(of: cam.recording) { _, recording in started = recording ? Date() : nil }
        .onChange(of: cam.status) { _, message in
            if !message.isEmpty && !cam.busy {
                UIAccessibility.post(notification: .announcement, argument: message)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { cancelTimer() }
            if phase == .background && cam.canCancelMacro { cam.cancelMacro() }
            if phase == .active && cam.lenses.isEmpty && cam.status.contains("Settings") &&
                AVCaptureDevice.authorizationStatus(for: .video) == .authorized && !cam.ready {
                cam.start()
            }
        }
    }
}

struct Lab:View {
    @Environment(\.dismiss) var dismiss
    @State private var picks:[PhotosPickerItem] = []
    @State private var columns = 2
    @State private var stack = true
    @State private var busy = false
    @State private var status = ""
    @State private var result:URL?
    @State private var preview:UIImage?
    func clear() {
        if let result { try? FileManager.default.removeItem(at:result) }
        result = nil; preview = nil; status = ""
    }
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Mode",selection:$stack) {
                        Text("Mosaic").tag(false); Text("Focus Stack").tag(true)
                    }.pickerStyle(.segmented)
                    if !stack { Stepper(columns == 1 ? "1 column" : "\(columns) columns",value:$columns,in:1...9) }
                    Text(stack ? "Keep the camera fixed. Choose shots of the same scene with focus moving from near to far." : "Overlap each shot by 25–40%. Select left to right, starting each new row at the left. For a vertical strip use one column.")
                        .font(.callout).foregroundStyle(.secondary)
                    PhotosPicker(selection:$picks,maxSelectionCount:9,selectionBehavior:.ordered,matching:.images,preferredItemEncoding:.current) {
                        Label(picks.isEmpty ? "Choose frames" : "\(picks.count) frames selected",systemImage:"photo.on.rectangle")
                    }
                    Button("Merge frames") { process() }
                        .disabled(picks.count < 2 || (!stack && picks.count % columns != 0))
                } footer: { Text("Use matching dimensions and complete rows. Start with two frames. Large images need more memory.") }
                .disabled(busy)
                if busy { ProgressView(status) }
                else if !status.isEmpty { Text(status) }
                if let result,let preview {
                    Section("Output") {
                        Image(uiImage:preview).resizable().scaledToFit()
                        Text(result.lastPathComponent).font(.caption.monospaced())
                        ShareLink(item:result) { Label("Export PNG",systemImage:"square.and.arrow.up") }
                    }
                }
            }
            .navigationTitle("Merge lab")
            .toolbar { Button("Done"){ dismiss() }.disabled(busy) }
            .interactiveDismissDisabled(busy)
            .onChange(of:picks) { _,_ in clear() }
            .onChange(of:columns) { _,_ in clear() }
            .onChange(of:stack) { _,_ in clear() }
        }
    }
    @MainActor func process() {
        clear(); busy = true
        Task {
            var urls:[URL] = []
            defer { busy = false; for url in urls { try? FileManager.default.removeItem(at:url) } }
            do {
                for item in picks {
                    status = "Loading \(urls.count+1) of \(picks.count)…"
                    guard let data = try await item.loadTransferable(type:Data.self) else { throw Problem("Cannot load frame.") }
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try data.write(to:url); urls.append(url)
                }
                status = "Aligning and blending…"
                let files = urls, count = stack ? 0 : columns
                let url = try await Task.detached(priority:.userInitiated) { try Merge().run(files,columns:count) }.value
                guard let src = CGImageSourceCreateWithURL(url as CFURL,nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(src,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:1400] as CFDictionary) else { throw Problem("Cannot read output.") }
                preview = UIImage(cgImage:cg); result = url; status = "Export before closing this sheet."
            } catch { status = error.localizedDescription }
        }
    }
}


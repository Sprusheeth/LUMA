import SwiftUI
import ImageIO
import PhotosUI
import Photos
import AVFoundation
import UIKit

@main struct Photeryn: App {
    var body: some Scene {
        WindowGroup {
            Finder()
                .preferredColorScheme(.dark)
                .tint(.signal)
        }
    }
}

private extension Color {
    static let signal = Color(red: 1, green: 0.76, blue: 0.31)
    static let ivory = Color(red: 0.969, green: 0.957, blue: 0.933)
}

private struct InstrumentGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    let interactive: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if opaque {
            content.background(Color(white: 0.14), in: Capsule())
        } else if #available(iOS 26.0, *) {
            if interactive {
                content.glassEffect(.regular.interactive(), in: Capsule())
            } else {
                content.glassEffect(.regular, in: Capsule())
            }
        } else {
            content.background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 0.7).allowsHitTesting(false))
        }
    }
}

private extension View {
    func instrument(_ interactive: Bool = false) -> some View {
        modifier(InstrumentGlass(interactive: interactive))
    }
}

final class LensView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    var focus: ((CGPoint) -> Void)?

    private var coordinator: AVCaptureDevice.RotationCoordinator?
    private var observation: NSKeyValueObservation?
    private var configuredID: String?

    func attach(_ device: AVCaptureDevice?) {
        guard device?.uniqueID != configuredID else { rotate(); return }
        configuredID = device?.uniqueID
        observation = nil
        coordinator = nil
        guard let device else { return }
        let rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
        coordinator = rotation
        observation = rotation.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.rotate() }
        }
    }

    private func rotate() {
        guard let angle = coordinator?.videoRotationAngleForHorizonLevelPreview,
              let connection = preview.connection,
              connection.videoRotationAngle != angle,
              connection.isVideoRotationAngleSupported(angle) else { return }
        connection.videoRotationAngle = angle
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        rotate()
    }

    @objc func tapped(_ gesture: UITapGestureRecognizer) {
        let p = gesture.location(in: self)
        let interest = preview.captureDevicePointConverted(fromLayerPoint: p)
        guard (0...1).contains(interest.x), (0...1).contains(interest.y) else { return }
        focus?(interest)
        let box = UIView(frame: CGRect(x: p.x-32, y: p.y-32, width: 64, height: 64))
        box.layer.borderColor = UIColor(Color.signal).cgColor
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
    let fill: Bool
    let device: AVCaptureDevice?
    let onFocus: (CGPoint) -> Void

    func makeUIView(context: Context) -> LensView {
        let v = LensView()
        v.preview.session = camera.session
        v.preview.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        v.focus = onFocus
        v.addGestureRecognizer(UITapGestureRecognizer(target: v, action: #selector(LensView.tapped(_:))))
        return v
    }

    func updateUIView(_ view: LensView, context: Context) {
        let gravity: AVLayerVideoGravity = fill ? .resizeAspectFill : .resizeAspect
        if view.preview.videoGravity != gravity { view.preview.videoGravity = gravity }
        view.focus = onFocus
        view.attach(device)
    }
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
                context.stroke(target, with: .color(.signal), lineWidth: 1.5)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private enum GateGuide: String, CaseIterable {
    case native = "4:3", square = "1:1", printFrame = "3:2", portrait = "5:4", wide = "16:9", cinema = "2.39:1"
    var ratio: CGFloat {
        switch self {
        case .native: return 4/3
        case .square: return 1
        case .printFrame: return 1.5
        case .portrait: return 1.25
        case .wide: return 16/9
        case .cinema: return 2.39
        }
    }
}

private struct GateOverlay: View {
    let guide: GateGuide
    let grid: Bool
    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let aspect = size.width > size.height ? guide.ratio : 1 / guide.ratio
            let w = min(size.width, size.height * aspect)
            let h = w / aspect
            ZStack {
                Path { p in
                    p.addRect(CGRect(origin:.zero,size:size))
                    p.addRect(CGRect(x:(size.width-w)/2,y:(size.height-h)/2,width:w,height:h))
                }.fill(.black.opacity(0.53),style:FillStyle(eoFill:true))
                CompositionGuides(grid:grid,macro:false)
                    .frame(width:w,height:h)
                    .overlay { Rectangle().strokeBorder(.white.opacity(0.7),lineWidth:0.8) }
            }.frame(width:size.width,height:size.height)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct FinderBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct PhotoSizes: View {
    @ObservedObject var camera:Camera
    var body: some View {
        Picker("Photo resolution",selection:$camera.resolution) {
            Text("Maximum").tag("Maximum")
            ForEach(["12 MP","24 MP","48 MP"],id:\.self) { tier in
                if let label = camera.sizes[tier] { Text(label).tag(tier) }
            }
            Text("Auto by light").tag("Auto")
            Text("Balanced").tag("Balanced")
        }
    }
}

private struct ExposureScale: View {
    let offset:Double
    var body:some View {
        Canvas { context,size in
            let width = max(0,size.width - 10)
            for i in 0...24 {
                let x = 5 + width * CGFloat(i)/24
                let length:CGFloat = i == 12 ? 10 : (i.isMultiple(of:4) ? 7 : 3)
                context.fill(Path(CGRect(x:x,y:10-length,width:1,height:length)),
                             with:.color(.white.opacity(i == 12 ? 0.95 : 0.42)))
            }
            if offset.isFinite {
                let x = 5 + width * CGFloat(min(3,max(-3,offset)) + 3)/6
                context.fill(Path(CGRect(x:x-1.5,y:0,width:3,height:10)),with:.color(.signal))
            }
        }.frame(height:10).accessibilityLabel("Exposure target offset")
            .accessibilityValue(String(format:"%+.1f EV",offset))
    }
}

struct Finder: View {
    @AppStorage("photeryn.cropPreview15") private var fillFinder = false
    private var immersive: Bool { fillFinder && !gate }
    @State private var gate = false
    @AppStorage("photeryn.instruments") private var showControls = true
    @State private var loupe = false
    @AppStorage("photeryn.history") private var showHistory = true
    @AppStorage("photeryn.look") private var look = RenderLook.natural.rawValue
    @AppStorage("photeryn.guide") private var guide = GateGuide.native
    @StateObject private var cam = Camera()
    @Environment(\.scenePhase) private var scenePhase
    @State private var macro = false
    @State private var studio = false
    @State private var stack = false
    private var stacking: Bool { (macro && stack) || studio }
    @AppStorage("photeryn.keepAnchor") private var keepAnchor = true
    @State private var key = ""
    @State private var adjusted = Set<String>()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selection
    @State private var format = "HEIF"
    @State private var flash = "Off"
    @AppStorage("photeryn.grid") private var grid = false
    @AppStorage("photeryn.level") private var level = false
    @State private var lab = false
    @State private var page = 0
    @AppStorage("photeryn.detail") private var detail = true
    @AppStorage("photeryn.singleDetail15") private var singleDetail = true
    @State private var previousSize = ""
    private func openTools(_ index:Int) {
        if cam.torchLevel > 0 { cam.light(0) }
        previousSize = cam.resolution
        page = index
        lab = true
    }
    @State private var delay = 0
    @State private var remaining = 0
    @State private var timer: Task<Void, Never>?
    @State private var started: Date?

    private var frozen: Bool { !cam.ready || cam.recoveryPreview || cam.busy || cam.recording || remaining > 0 }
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

    private func change(_ device: AVCaptureDevice, video: Bool = false, autoMacro: Bool = false, studio: Bool = false, openGate: Bool = false) {
        loupe = false
        gate = openGate
        macro = autoMacro
        self.studio = studio
        flash = "Off"
        key = ""
        adjusted.removeAll()
        stack = false
        if video { delay = 0 }
        cam.configure(device, video, studio, closeUp: autoMacro)
    }

    private func label(_ device: AVCaptureDevice) -> String {
        if device.position == .front { return "Front" }
        switch device.deviceType {
        case .builtInUltraWideCamera: return "0.5×"
        case .builtInTelephotoCamera: return "Tele"
        default: return "1×"
        }
    }

    private var raw: Bool { format.contains("RAW") }
    private var opposite: AVCaptureDevice? {
        if selected?.position == .front { return mainLens ?? ultra }
        return cam.lenses.first { $0.position == .front && $0.deviceType == .builtInUltraWideCamera }
            ?? cam.lenses.first { $0.position == .front }
    }
    private var animation: Animation? { reduceMotion ? nil : .snappy(duration: 0.24) }
    private var captureInfo: String {
        if gate && !cam.video { return guide.rawValue + " · " + (raw ? "RAW" : (cam.manualExposure ? "M" : (cam.resolution == "Maximum" ? "MAX" : cam.resolution))) }
        if studio { return "AVG  ·  PNG" }
        if macro && stack { return "STACK  ·  PNG" }
        if cam.video { return cam.maximum.replacingOccurrences(of:"4:3 ",with:"") }
        if raw { return format }
        return "\(format)  ·  \(cam.manualExposure ? "M" : (cam.resolution == "Maximum" ? "MAX" : cam.resolution.uppercased()))"
    }

    @ViewBuilder private var movieSettings: some View {
        ForEach(["SDR","HDR · HLG","Open Gate · 4:3","ProRes · 422"],id:\.self) { group in
            let available = cam.profiles.filter { item in
                if item.pro { return group == "ProRes · 422" }
                if item.full { return group == "Open Gate · 4:3" }
                return group == (item.hdr ? "HDR · HLG" : "SDR")
            }
            if !available.isEmpty {
                Menu(group) {
                    ForEach(available, id: \.self) { profile in
                        Button {
                            guard let selected, !frozen, profile != cam.profile else { return }
                            key = ""
                            adjusted.removeAll()
                            cam.configure(selected,true,movieProfile:profile)
                        } label: {
                            if cam.profile == profile { Label(profile.name, systemImage:"checkmark") }
                            else { Text(profile.name) }
                        }
                    }
                }
            }
        }
        Picker("Codec", selection:$cam.codec) {
            ForEach(cam.codecs,id: \.self) { name in
                Text(name).tag(name)
            }
        }
        if let profile = cam.profile, !profile.hdr && !profile.pro {
            Menu(cam.bitrate == 0 ? "Bitrate · Auto" : "Bitrate · \(cam.bitrate) Mbps") {
                ForEach([0,12,25,50,75,100,150,200],id:\.self) { rate in
                    Button {
                        cam.chooseRate(rate)
                        adjusted.removeAll()
                        key = ""
                    } label: {
                        let name = rate == 0 ? "Automatic" : "\(rate) Mbps target"
                        if rate == cam.bitrate { Label(name,systemImage:"checkmark") } else { Text(name) }
                    }
                }
            }
        }
        Text("Changing format resets manual controls and bitrate. 4:3 uses the camera’s advertised frame. ProRes requires a supported lens and format.")
    }

    private var bar: some View {
        HStack(spacing: 6) {
            Button { openTools(2) } label: {
                Image("BrandMark").resizable().scaledToFit().frame(width: 26, height: 26)
                    .frame(width: 44,height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("PHOTERYN settings")
            .shadow(color: .black, radius: 4)
            if selected?.hasTorch == true {
                Menu {
                    Button("Off") { cam.light(0) }
                    ForEach([5,15,30,50,75,100],id:\.self) { amount in
                        Button {
                            flash = "Off"
                            cam.light(amount)
                        } label: {
                            let name = amount == 100 ? "Maximum" : "\(amount)%"
                            if cam.torchLevel == amount { Label(name,systemImage:"checkmark") }
                            else { Text(name) }
                        }
                    }
                    if !stacking && !cam.video && !raw && !cam.manualExposure {
                        Section("Single-shot flash") {
                            ForEach(cam.flashes,id:\.self) { mode in
                                Button("Flash " + mode) { cam.light(0); flash = mode }
                            }
                        }
                    }
                } label: {
                    HStack(spacing:3) {
                        Image(systemName:cam.torchLevel > 0 ? "flashlight.on.fill" : "flashlight.off.fill")
                        if cam.torchLevel > 0 { Text("\(cam.torchLevel)%").font(.caption.monospacedDigit()) }
                    }.foregroundStyle(cam.torchLevel > 0 ? Color.signal : .white)
                        .padding(.horizontal,6).frame(minWidth:44,minHeight:44).instrument(true)
                }.accessibilityLabel("Continuous light, \(cam.torchLevel) percent")
            }
            if !stacking {
                Button {
                    showControls.toggle()
                    if !showControls { key = "" }
                } label: {
                    Image(systemName:"slider.horizontal.3")
                        .foregroundStyle(showControls || !adjusted.isEmpty ? Color.signal : .white)
                        .frame(width:44,height:44).instrument(true)
                }.accessibilityLabel(showControls ? "Hide manual controls" : "Show manual controls")
            }
            Spacer(minLength: 0)
            if !cam.video && (stacking || !raw) {
                ViewThatFits(in:.horizontal) {
                    Text((stacking ? detail : (singleDetail && cam.resolution != "24 MP")) ? look.uppercased() : (stacking ? "STACK" : "ORIGINAL"))
                        .font(.system(size:10,weight:.bold,design:.monospaced)).tracking(1.2)
                        .foregroundStyle(detail ? Color.signal : Color.ivory).fixedSize()
                    Color.clear.frame(width:0,height:0)
                }
                .layoutPriority(-1)
                .shadow(color:.black,radius:3)
            }
            Menu {
                if cam.video { movieSettings }
                if gate && !cam.video {
                    Picker("Framing guide",selection:$guide) {
                        ForEach(GateGuide.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }
                    Text("Guides only. Saves the full delivered image at native zoom.")
                }
                if !stacking && !cam.video {
                    Picker("Format", selection: $format) {
                        ForEach(cam.formats, id: \.self) { Text($0) }
                    }
                    if !raw && !cam.manualExposure {
                        PhotoSizes(camera:cam)
                        if cam.resolution == "24 MP" { Text("Deferred · final image in Photos") }
                    } else {
                        Text(raw ? "RAW dimensions depend on this lens." : "Manual exposure prioritizes shutter speed and ISO.")
                    }
                }
                if !cam.lastCapture.isEmpty {
                    Section("Last capture") {
                        Text(cam.lastCapture)
                        if !cam.lastDimensions.isEmpty { Text(cam.lastDimensions) }
                    }
                }
                if macro && stack { Text("Automatic focus stack · Ultra Wide") }
                if studio { Text("Frame averaging · Main") }
                if cam.video { Text("Video · \(cam.maximum) · \(cam.codec)") }
            } label: {
                HStack(spacing: 6) {
                    Text(captureInfo).font(.system(size: 12, weight: .semibold, design: .monospaced))
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                }
                .padding(.horizontal, 10).frame(minHeight: 44).instrument(true)
            }
            .accessibilityLabel("Capture settings, \(captureInfo)")
            Menu {
                Button { openTools(2) } label: { Label("Settings",systemImage:"gearshape") }
                Button { openTools(1) } label: { Label("Merge Lab",systemImage:"square.stack.3d.up") }
                if !gate {
                    Toggle(isOn:$fillFinder) { Label("Crop preview to fill screen",systemImage:"viewfinder") }
                }
                Toggle(isOn: $grid) { Label("Grid", systemImage: "grid") }
                Toggle(isOn: $level) { Label("Horizon level", systemImage: "level") }
                if !cam.video {
                    Toggle(isOn:$loupe) { Label("3× preview only",systemImage:"magnifyingglass") }
                }
                if stacking { Toggle("Save first JPEG too", isOn: $keepAnchor) }
                if !cam.video {
                    if !stacking && !raw && !cam.manualExposure && cam.torchLevel == 0 {
                        Picker("Flash", selection: $flash) {
                            ForEach(cam.flashes, id: \.self) { Text($0) }
                        }
                    }
                    Picker("Timer", selection: $delay) {
                        ForEach([0, 3, 10], id: \.self) { Text($0 == 0 ? "Off" : "\($0) s") }
                    }
                }
                if !stacking { Button("Full Auto", action: resetControls) }
            } label: {
                Image(systemName:"ellipsis").font(.system(size: 17, weight: .medium))
                    .foregroundStyle(delay > 0 || (flash != "Off" && !raw && !cam.manualExposure) ? Color.signal : .white)
                    .frame(width: 44, height: 44).instrument(true)
            }
            .accessibilityLabel("Camera options")
        }
        .foregroundStyle(.white)
        .disabled(frozen)
        .minimumScaleFactor(0.65)
        .lineLimit(1)
    }

    private func resetControls() {
        cam.automatic("All")
        adjusted.removeAll()
        key = ""
        flash = "Off"
    }

    private func releaseControl(_ setting:String) {
        if setting == "Zoom" {
            cam.adjust("Zoom",1)
        } else { cam.automatic(setting) }
        if ["Time","ISO","EV"].contains(setting) { adjusted.subtract(["Time","ISO","EV"]) }
        else { adjusted.remove(setting) }
        key = ""
    }

    private var optics: some View {
        HStack(spacing: 0) {
            ForEach(cam.lenses.filter { $0.position == .back }, id: \.uniqueID) { lens in
                let active = lens.uniqueID == cam.selected
                Button { change(lens, video: cam.video, openGate:gate) } label: {
                    Text(label(lens)).font(.system(size: 14, weight: .bold)).monospacedDigit()
                        .foregroundStyle(active ? Color.signal : .white)
                        .frame(width: 48, height: 36)
                        .background(active ? Color.black.opacity(0.60) : .clear, in: Capsule())
                        .frame(height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(lens.localizedName)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4).instrument()
        .disabled(frozen)
    }

    private var mode: String {
        if studio { return "Studio" }
        if macro { return "Macro" }
        return cam.video ? "Video" : (gate ? "Open Gate" : "Photo")
    }

    private func modes(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            ForEach(["Macro", "Photo", "Open Gate", "Studio", "Video"], id: \.self) { item in
                let active = mode == item
                Button {
                    guard !active else { return }
                    if item == "Macro" {
                        if let ultra { change(ultra, autoMacro: true) }
                    } else if item == "Open Gate" {
                        if let lens = selected?.position == .back ? selected : mainLens { change(lens,openGate:true) }
                    } else if item == "Studio" {
                        if let mainLens { change(mainLens, studio: true) }
                    } else if let lens = (macro ? (mainLens ?? selected) : selected) {
                        change(lens, video: item == "Video")
                    }
                } label: {
                    Text(item)
                        .font(.system(size:13,weight:active ? .semibold : .medium))
                        .foregroundStyle(active ? Color.signal : Color.white.opacity(0.92))
                        .shadow(color:.black.opacity(0.85),radius:3,y:1)
                        .lineLimit(1).minimumScaleFactor(0.68)
                        .frame(maxWidth:.infinity,minHeight:44)
                        .background {
                            if active {
                                Capsule().fill(.white.opacity(0.14))
                                    .matchedGeometryEffect(id:"mode",in:selection).padding(3)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(item == "Macro" ? "Macro" : item)
                .accessibilityAddTraits(active ? .isSelected : [])
                .disabled((item == "Macro" && ultra?.isFocusModeSupported(.continuousAutoFocus) != true) || (item == "Studio" && mainLens == nil) || frozen)
            }
        }
        .padding(2)
        .background(.black.opacity(0.42),in:RoundedRectangle(cornerRadius:25,style:.continuous))
        .overlay { RoundedRectangle(cornerRadius:25).strokeBorder(.white.opacity(0.13),lineWidth:0.6).allowsHitTesting(false) }
        .frame(maxWidth: vertical ? 78 : 440)
        .animation(animation, value: mode)
    }

    private func value(_ x: Double, for setting: String) -> String {
        guard x.isFinite else { return "Auto" }
        switch setting {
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

    private func measured(_ setting:String) -> Double? {
        guard let lens = selected, cam.ready, !cam.busy else { return nil }
        switch setting {
        case "ISO": return lens.iso > 0 ? Double(lens.iso) : nil
        case "Time":
            let t = lens.exposureDuration.seconds
            return t.isFinite && t > 0 ? log2(t) : nil
        case "WB":
            let kelvin = ReadKelvin(lens)
            return kelvin.isFinite && kelvin > 0 ? Double(kelvin) : nil
        case "Focus": return Double(lens.lensPosition)
        case "Zoom": return Double(lens.videoZoomFactor)
        default: return Double(lens.exposureTargetBias)
        }
    }

    private func instrumentButton(_ setting:String) -> some View {
        let active = key == setting
        let manual = ["ISO","Time"].contains(setting) ? cam.manualExposure || cam.exposureHeld : adjusted.contains(setting)
        let live = measured(setting)
        let reading = (live ?? cam.values[setting]).map { value($0,for:setting) } ?? "–"
        let label = setting == "Time" ? "SPEED" : setting.uppercased()
        return Button {
            withAnimation(animation) { key = active ? "" : setting }
        } label: {
            VStack(spacing:4) {
                HStack(spacing:3) {
                    if manual { Circle().fill(Color.signal).frame(width:4,height:4) }
                    Text(label).tracking(0.6).font(.system(size:9,weight:.semibold))
                }.foregroundStyle(active ? Color.signal : .white.opacity(0.72))
                Text(reading).font(.system(size:13,weight:.semibold,design:.monospaced))
                    .foregroundStyle(active || manual ? Color.signal : .white)
            }
            .lineLimit(1).minimumScaleFactor(0.58)
            .frame(maxWidth:.infinity,minHeight:44)
            .background(active ? Color.signal.opacity(0.15) : .clear,in:RoundedRectangle(cornerRadius:9))
            .contentShape(Rectangle())
        }
        .accessibilityLabel(name(setting)).accessibilityValue((manual ? "Manual " : "Live ") + reading)
        .accessibilityHint(active ? "Hide adjustment" : "Adjust " + name(setting))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func controls(at date:Date) -> some View {
        let offset = Double(selected?.exposureTargetOffset ?? 0)
        return VStack(spacing:0) {
            HStack(spacing:1) {
                ForEach(["EV","ISO","Time","WB","Focus","Zoom"],id:\.self) { k in
                    if !(gate && k == "Zoom"), let range = cam.ranges[k], range.lowerBound < range.upperBound {
                        instrumentButton(k)
                    }
                }
            }
            ExposureScale(offset:offset)
        }
        .padding(.horizontal,3).padding(.bottom,5)
        .disabled(!cam.ready || cam.busy || remaining > 0)
    }

    private func adjust(_ setting: String, to x: Double) {
        if setting == "EV" { adjusted.subtract(["ISO", "Time"]) }
        if setting == "ISO" || setting == "Time" { adjusted.remove("EV") }
        adjusted.insert(setting)
        cam.adjust(setting, x)
    }

    @ViewBuilder private var adjustment: some View {
        if let range = cam.ranges[key], range.lowerBound < range.upperBound {
            let setting = key
            let sensor = measured(setting)
            let automatic = !adjusted.contains(setting) && !(cam.manualExposure && ["ISO","Time"].contains(setting))
            let initial = automatic ? sensor ?? cam.values[setting] : cam.values[setting]
            let current = min(range.upperBound,max(range.lowerBound,initial ?? range.lowerBound))
            HStack(spacing: 6) {
                Button(setting == "Zoom" ? "1x" : (["ISO","Time"].contains(setting) ? "Auto AE" : "Auto")) { releaseControl(setting) }
                    .font(.caption.bold()).frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel(["ISO","Time"].contains(setting) ? "Auto exposure" : "Reset " + name(setting)).disabled(frozen)
                Slider(value: Binding(get: { current }, set: { adjust(setting, to: $0) }), in: range)
                    .tint(.signal)
                    .accessibilityLabel(name(setting))
                    .accessibilityValue(value(current, for: setting))
                Text(value(current, for: setting))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .lineLimit(1).minimumScaleFactor(0.72).frame(width: 76)
                Button { withAnimation(animation) { key = "" } } label: {
                    Image(systemName: "checkmark").frame(width: 44, height: 44)
                }.accessibilityLabel("Close slider")
            }
            .padding(.horizontal, 7).instrument()
            .disabled(!cam.ready || cam.busy || remaining > 0)
        }
    }

    @AppStorage("photeryn.planes") private var planes = 9

    private func markButton(_ first: Bool) -> some View {
        let position = first ? cam.markA : cam.markB
        let title = first ? "A" : "B"
        return Button { cam.markFocus(first:first) } label: {
            VStack(spacing:3) {
                Text("MARK " + title).font(.system(size:10,weight:.semibold)).tracking(0.6)
                Text(position.map { String(format:"%.3f",Double($0)) } ?? "—")
                    .font(.system(size:13,weight:.semibold,design:.monospaced))
            }
            .frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
            .foregroundStyle(position == nil ? Color.white : Color.signal)
        }.accessibilityHint("Tap a detail and let focus settle before marking it.")
    }

    private var focusRange: some View {
        HStack(spacing:2) {
            Button {
                cam.clearMarks()
                cam.status = ""
                cam.automatic("Focus")
            } label: {
                Text("AUTO").font(.system(size:12,weight:.bold)).tracking(0.6)
                    .frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
            }.foregroundStyle(cam.markA == nil && cam.markB == nil ? Color.signal : .white)
            markButton(true)
            markButton(false)
            Menu {
                Picker("Marked range",selection:$planes) {
                    ForEach([5,9,15],id:\.self) { count in Text("\(count) planes").tag(count) }
                }
                Text("Tap a depth, wait for focus, then mark A. Repeat at the other depth for B.")
            } label: {
                VStack(spacing:3) {
                    Text("A–B RANGE").font(.system(size:10,weight:.semibold)).tracking(0.5)
                    Text("\(planes) ▾").font(.system(size:13,weight:.semibold,design:.monospaced))
                        .foregroundStyle(Color.signal)
                }.frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
            }
        }.lineLimit(1).minimumScaleFactor(0.72).disabled(frozen)
    }

    private var macroPanel: some View {
        VStack(spacing: 3) {
            if cam.busy {
                if cam.macroTotal > 0 {
                    HStack(spacing: 5) {
                        ForEach(0..<cam.macroTotal, id: \.self) { index in
                            Capsule().fill(index < cam.macroStep || cam.macroBlending ? Color.signal : Color.white.opacity(0.23))
                                .frame(height: 4)
                        }
                    }.padding(.horizontal, 24).accessibilityHidden(true)
                }
                HStack(spacing: 8) {
                    if cam.macroStep == 0 || cam.macroBlending {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                    }
                    Text(cam.status).font(.footnote.weight(.semibold))
                        .monospacedDigit().multilineTextAlignment(.center)
                }
                if cam.macroTotal > 0 && cam.macroMegapixels > 0 {
                    Text("\(cam.macroTotal) \(studio ? "frames" : "focus planes")  ·  \(cam.macroMegapixels) MP target")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if studio {
                HStack(spacing:10) {
                    Image(systemName:"square.stack.3d.up").foregroundStyle(Color.signal)
                    Text("Frame averaging").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("Hold steady").font(.caption).foregroundStyle(.secondary)
                }.padding(.horizontal,14).frame(minHeight:44)
            } else {
                focusRange
            }
        }
        .accessibilityElement(children: .contain)
        .frame(maxWidth: .infinity)
    }

    private var status: some View {
        VStack(spacing: 0) {
            Text(cam.status)
                .font(.callout.weight(.medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12).padding(.vertical, 9)
            if let percent = cam.exportPercent, cam.busy {
                ProgressView(value:Double(percent),total:100)
                    .frame(width:210).tint(.signal)
                Text("PNG · \(percent)%").font(.caption.monospaced()).padding(.vertical,8)
            }
            if cam.needsRestart {
                Button("Start recovery preview") {
                    key = ""; adjusted.removeAll(); studio = false; macro = false; stack = false; gate = false
                    cam.start(recover:true)
                }.frame(minHeight:44)
                Button("View camera log") { openTools(2) }.frame(minHeight:44)
            } else if cam.recoveryPreview, let mainLens {
                Button("Restore full camera") { change(mainLens) }.frame(minHeight:44)
            } else if needsSettings {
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
    private func focus(_ point: CGPoint) {
        adjusted.remove("Focus")
        cam.tap(point)
    }

    // One preview layer stays connected as controls expand and the phone rotates.
    // Only the preview gravity changes. Capture dimensions and lens zoom stay untouched.
    private func liveImage(_ proxy: GeometryProxy, _ anchor: Anchor<CGRect>?) -> some View {
        let screen = CGRect(origin:.zero,size:proxy.size)
        let rect = gate ? (anchor.map { proxy[$0] } ?? screen) : screen
        let ratio: CGFloat = cam.video ? (cam.profile?.aspect ?? 16.0/9.0) : 4.0/3.0
        let aspect = screen.width > screen.height ? ratio : 1 / ratio
        let width = immersive ? rect.width : min(rect.width,rect.height * aspect)
        let height = immersive ? rect.height : width / aspect
        return Preview(camera:cam,fill:immersive,device:cam.ready ? selected : nil,onFocus:focus)
            .frame(width:rect.width,height:rect.height)
            .scaleEffect(loupe ? 3 : 1)
            .clipped()
            .contentShape(Rectangle())
            .allowsHitTesting(!frozen)
            .accessibilityLabel(immersive ? "Full screen preview, edges cropped" : "Full frame preview")
            .overlay {
                ZStack {
                    if !loupe {
                        if gate && !cam.video { GateOverlay(guide:guide,grid:grid) }
                        else { CompositionGuides(grid:grid,macro:macro) }
                    }
                    if level && cam.ready { HorizonGuide() }
                }.frame(width:width,height:height).allowsHitTesting(false)
            }
            .overlay {
                if !gate {
                    LinearGradient(stops:[
                        .init(color:.black.opacity(0.60),location:0),
                        .init(color:.clear,location:0.22),
                        .init(color:.clear,location:0.68),
                        .init(color:.black.opacity(0.66),location:1)
                    ], startPoint:.top,endPoint:.bottom).allowsHitTesting(false)
                }
            }
            .position(x:rect.midX,y:rect.midY)
    }

    private func viewfinder(wide: Bool) -> some View {
        ZStack {
            Color.clear.allowsHitTesting(false)
                .anchorPreference(key:FinderBounds.self,value:.bounds) { $0 }
                .padding(.top,wide ? 48 : 0)
                .padding(.bottom,(!stacking || macro) ? 52 : 0)
            Group {
                if remaining > 0 {
                    Text("\(remaining)").font(.system(size: 86, weight: .thin))
                        .shadow(radius: 8).monospacedDigit()
                } else if (!cam.status.isEmpty || cam.recoveryPreview || cam.needsRestart) && !(stacking && cam.busy) {
                    status.frame(maxHeight: .infinity, alignment: cam.ready ? .top : .center)
                } else if let started, cam.recording {
                    Text(started, style: .timer).font(.headline.monospacedDigit())
                        .fixedSize().padding(.horizontal, 16).padding(.vertical, 6)
                        .background(.red, in: Capsule())
                        .padding(.top, 10)
                        .frame(maxHeight: .infinity, alignment: .top)
                } else if !stacking && !cam.video && (delay > 0 || (flash != "Off" && !raw && !cam.manualExposure)) {
                    HStack {
                        if delay > 0 { Label("\(delay)s", systemImage: "timer") }
                        if flash != "Off" && !raw && !cam.manualExposure { Label(flash, systemImage: "bolt.fill") }
                    }
                    .font(.caption.bold()).foregroundStyle(Color.signal)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.black.opacity(0.65), in: Capsule())
                    .padding(.top, 10).frame(maxHeight: .infinity, alignment: .top)
                }
            }.padding(.top,wide ? 44 : 0)
            if loupe || (cam.values["Zoom"] ?? 1) > cam.upscaleAt {
                VStack {
                    if loupe {
                        Button("3× preview only  ×") { loupe = false }
                            .padding(.horizontal,14).frame(height:44).background(.black.opacity(0.75),in:Capsule())
                    } else {
                        Text("Digital zoom").padding(8).background(.black.opacity(0.7),in:Capsule())
                    }
                    Spacer()
                }.font(.caption.bold()).foregroundStyle(Color.signal).padding(.top,wide ? 96 : 56)
            }
            if (!stacking || macro) && cam.ready && !cam.busy && remaining == 0 {
                VStack {
                    Spacer(minLength: 0)
                    if key.isEmpty {
                        if macro { macroChoice }
                        else {
                            HStack(spacing:10) {
                                if selected?.position == .back { optics }
                                if showControls && !cam.manualExposure && selected?.isExposureModeSupported(.locked) == true {
                                    Button { cam.holdExposure() } label: {
                                        Label(cam.exposureHeld ? "AE LOCK" : "AE",systemImage:cam.exposureHeld ? "lock.fill" : "lock.open")
                                            .font(.caption.bold()).foregroundStyle(cam.exposureHeld ? Color.signal : .white)
                                            .padding(.horizontal,12).frame(height:44).instrument(true)
                                    }.disabled(frozen)
                                }
                            }
                        }
                    } else {
                        adjustment.frame(maxWidth: 400).transition(.opacity)
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 10)
            }
        }.clipped()
    }

    private var macroChoice: some View {
        HStack(spacing: 2) {
            ForEach([false,true],id: \.self) { useStack in
                Button {
                    guard useStack != stack, let ultra else { return }
                    stack = useStack
                    flash = "Off"
                    adjusted.removeAll()
                    cam.configure(ultra,false,useStack,closeUp:true)
                } label: {
                    Text(useStack ? "Focus Stack" : "Single")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(stack == useStack ? Color.black : Color.white)
                        .padding(.horizontal,16).frame(height:36)
                        .background(stack == useStack ? Color.signal : Color.clear,in:Capsule())
                        .frame(height:44).contentShape(Capsule())
                }
                .disabled(frozen || (useStack && !cam.canStack))
                .accessibilityAddTraits(stack == useStack ? .isSelected : [])
            }
        }.padding(.horizontal,4).instrument()
    }

    private func expose() {
        if stacking { cam.automaticMacro(studio: studio) }
        else { cam.shoot(format,flash,macro:macro,gate:gate ? guide.rawValue : nil) }
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
        remaining = 0
    }

    private func trigger() {
        loupe = false
        if cam.canCancelMacro { cam.cancelMacro(); return }
        if remaining > 0 { cancelTimer(); return }
        guard cam.ready && !cam.busy else { return }
        guard !cam.video && delay > 0 else { expose(); return }
        remaining = delay
        timer = Task { @MainActor in
            while remaining > 0 {
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
                guard !Task.isCancelled else { return }
                remaining -= 1
            }
            guard scenePhase == .active else { return }
            expose()
            timer = nil
        }
    }

    private var shutterLabel: String {
        if cam.canCancelMacro { return "Cancel \(mode) capture" }
        if remaining > 0 { return "Cancel timer" }
        if cam.recording { return "Stop recording" }
        if cam.video { return "Start recording" }
        if studio { return "Capture averaged studio photo" }
        return stack ? "Capture automatic focus stack" : (macro ? "Take single macro photo" : "Take photo")
    }

    private var shutter: some View {
        let cancel = cam.canCancelMacro || remaining > 0
        return Button(action: trigger) {
            ZStack {
                Circle().strokeBorder(Color.ivory.opacity(cam.busy ? 0.35 : 1), lineWidth: 3)
                if cam.macroTotal > 0 && !cam.macroBlending {
                    Circle().trim(from:0,to:min(1,CGFloat(cam.macroStep)/CGFloat(cam.macroTotal)))
                        .stroke(Color.signal,style:StrokeStyle(lineWidth:3,lineCap:.round))
                        .padding(1.5).rotationEffect(.degrees(-90))
                        .animation(animation,value:cam.macroStep)
                }
                if cancel {
                    Image(systemName: "xmark").font(.title2.weight(.medium))
                } else if cam.busy && !cam.recording {
                    ProgressView().tint(.white)
                } else {
                    RoundedRectangle(cornerRadius: cam.recording ? 7 : 32)
                        .fill(cam.video ? Color.red : Color.ivory)
                        .frame(width: cam.recording ? 32 : 62, height: cam.recording ? 32 : 62)
                }
            }
            .frame(width: 76, height: 76)
            .background(.black.opacity(0.26),in:Circle())
            .shadow(color:.black.opacity(0.32),radius:6,y:2)
            .contentShape(Circle())
            .animation(animation, value: cam.recording)
        }
        .disabled(!cancel && (!cam.ready || cam.busy || cam.recoveryPreview))
        .accessibilityLabel(shutterLabel)
    }

    private func captureRail(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
        return ZStack {
            layout {
                Button { openTools(0) } label: {
                    VStack(spacing: 3) {
                        if cam.hasRecovery {
                            Image(systemName:"exclamationmark.icloud").foregroundStyle(Color.signal)
                            Text("Pending").font(.caption2)
                        } else if showHistory, let url = cam.lastPreview {
                            HistoryPreview(url:url,side:128).id(cam.lastCapture)
                                .frame(width:44,height:44).clipShape(Circle())
                        } else {
                            Image(systemName: "photo.on.rectangle").font(.system(size: 19))
                            Text("Gallery").font(.system(size: 10, weight: .medium))
                        }
                    }
                    .frame(width: 54, height: 54).instrument(true)
                }
                .accessibilityLabel(cam.hasRecovery ? "Gallery, pending save" : "Gallery, Merge and Settings")
                .disabled(cam.busy || cam.recording || remaining > 0)
                Spacer(minLength: 80)
                if cam.canCancelMacro || remaining > 0 {
                    Button("Cancel", action: trigger).font(.caption.bold()).frame(width: 54, height: 54)
                } else if gate {
                    Menu {
                        Picker("Guide only · full image saved",selection:$guide) {
                            ForEach(GateGuide.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                        }
                    } label: {
                        Image(systemName:"aspectratio").font(.title2).frame(width:54,height:54).instrument(true)
                    }.disabled(frozen).accessibilityLabel("Framing guide, \(guide.rawValue)")
                } else if !stacking && !macro, let opposite {
                    Button { change(opposite, video: cam.video) } label: {
                        Image(systemName: "arrow.triangle.2.circlepath.camera")
                            .font(.system(size: 22)).frame(width: 54, height: 54).instrument(true)
                    }.disabled(frozen).accessibilityLabel("Switch front and rear camera")
                } else {
                    Button { openTools(2) } label: {
                        Image(systemName:"gearshape").font(.system(size:20,weight:.medium))
                            .frame(width:54,height:54).instrument(true)
                    }.disabled(cam.busy || cam.recording).accessibilityLabel("Settings")
                }
            }
            shutter
        }
    }

    @ViewBuilder private var meters: some View {
        if stacking { macroPanel }
        else if cam.ready && !cam.recoveryPreview {
            TimelineView(.periodic(from:.now,by:0.35)) { context in
                controls(at:context.date)
            }
        }
    }

    private var deck: some View {
        meters
            .padding(.horizontal,6)
            .frame(maxWidth:480,minHeight:48)
            .background(.black.opacity(0.76),in:RoundedRectangle(cornerRadius:15,style:.continuous))
            .overlay {
                RoundedRectangle(cornerRadius:15,style:.continuous)
                    .strokeBorder(.white.opacity(0.095),lineWidth:0.7)
                    .allowsHitTesting(false)
            }
    }

    private var portraitFinder: some View {
        VStack(spacing:4) {
            bar.padding(.horizontal,10)
            viewfinder(wide:false).frame(maxWidth:.infinity,maxHeight:.infinity)
            if stacking || showControls { deck.padding(.horizontal,10) }
            modes(vertical:false).padding(.horizontal,10)
            captureRail(vertical:false).padding(.horizontal,28).padding(.vertical,8)
        }
    }

    // Float the format strip along the top in landscape. Let the preview
    // extend behind it while reserving space for the status and focus UI.
    private var landscapeFinder: some View {
        HStack(spacing:6) {
            modes(vertical:true)
            VStack(spacing:3) {
                viewfinder(wide:true)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
                    .overlay(alignment:.top) { bar.padding(.horizontal,4) }
                if stacking || showControls { deck }
            }
            captureRail(vertical:true).padding(.vertical,14)
        }
    }

    var body: some View {
        GeometryReader { geo in
            Group {
                if geo.size.width > geo.size.height { landscapeFinder }
                else { portraitFinder }
            }
            .frame(width:geo.size.width,height:geo.size.height)
        }
        .backgroundPreferenceValue(FinderBounds.self) { anchor in
            GeometryReader { proxy in liveImage(proxy,anchor) }
                .ignoresSafeArea(.container,edges:.all)
        }
        .statusBarHidden(true)
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .background(Color.black.ignoresSafeArea())
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .sensoryFeedback(.selection, trigger: mode)
        .sensoryFeedback(.selection, trigger: key)
        .sheet(isPresented:$lab,onDismiss:{
            if previousSize != cam.resolution, !cam.video, !stacking, let selected {
                key = ""
                adjusted.removeAll()
                cam.configure(selected,false,false,closeUp:macro)
            }
        }) {
            TabView(selection:$page) {
                Gallery(camera:cam).tabItem { Label("Gallery",systemImage:"photo.on.rectangle") }.tag(0)
                Lab().tabItem { Label("Merge",systemImage:"square.stack.3d.up") }.tag(1)
                CameraSettings(camera:cam).tabItem { Label("Settings",systemImage:"gearshape") }.tag(2)
            }.tint(.signal)
        }
        .onAppear { if cam.lenses.isEmpty { cam.start() } }
        .onChange(of:cam.resolution) { _,_ in
            if !lab, cam.ready, !cam.video, !stacking, let selected {
                key = ""
                adjusted.removeAll()
                cam.configure(selected,false,false,closeUp:macro)
            }
        }
        .onChange(of: cam.ready) { _, ready in
            if ready && !cam.video && !stacking && !cam.formats.contains(format) {
                format = cam.formats.first ?? "JPEG"
            }
        }
        .onChange(of: cam.recording) { _, recording in started = recording ? Date() : nil }
        .task(id:cam.status) {
            let message = cam.status
            guard message.contains("saved to Photos"), !message.contains("only"),
                  !message.contains("unavailable"), !message.contains("pending"),
                  !message.contains("failed"), !message.contains("incomplete"),
                  !message.contains("developing"), !message.contains("first frame") else { return }
            do { try await Task.sleep(for:.seconds(2.5)) } catch { return }
            if !cam.busy && cam.status == message { cam.status = "" }
        }
        .onChange(of: cam.status) { _, message in
            if !message.isEmpty && !cam.busy {
                UIAccessibility.post(notification: .announcement, argument: message)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { cancelTimer() }
            if phase == .background || phase == .active { cam.setBackground(phase == .background) }
            if phase == .background { cam.light(0) }
            if phase == .background && cam.canCancelMacro { cam.cancelMacro() }
            if phase == .active && cam.lenses.isEmpty && cam.status.contains("Settings") &&
                AVCaptureDevice.authorizationStatus(for: .video) == .authorized && !cam.ready {
                cam.start()
            }
        }
    }
}

private struct HistoryPreview: View {
    let url: URL
    let side: Int
    @State private var photo: UIImage?
    var body: some View {
        Group {
            if let photo { Image(uiImage:photo).resizable().scaledToFit() }
            else { Image(systemName:"photo").foregroundStyle(.secondary).accessibilityLabel("Preview unavailable") }
        }
        .task(id:url) {
            let file = url, length = side
            let bitmap = await Task.detached(priority:.userInitiated) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(file as CFURL,nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source,0,[
                    kCGImageSourceCreateThumbnailFromImageAlways:true,
                    kCGImageSourceThumbnailMaxPixelSize:length] as CFDictionary)
            }.value
            guard !Task.isCancelled else { return }
            photo = bitmap.map { UIImage(cgImage:$0) }
        }
    }
}

private struct Review: View {
    let item: CaptureEntry
    @State private var original = false
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                if FileManager.default.fileExists(atPath:item.path(".jpg").path) {
                    HistoryPreview(url:item.path(original ? "-original.jpg" : ".jpg"),side:1600)
                        .frame(maxWidth:.infinity)
                    if FileManager.default.fileExists(atPath:item.path("-original.jpg").path) {
                        Picker("Compare",selection:$original) {
                            Text("Original").tag(true)
                            Text("Result").tag(false)
                        }.pickerStyle(.segmented)
                    }
                } else if FileManager.default.fileExists(atPath:item.path("-original.jpg").path) {
                    HistoryPreview(url:item.path("-original.jpg"),side:1600).frame(maxWidth:.infinity)
                    Text("Original preview · open Photos for the result").font(.footnote)
                } else { Label("View the saved file in Photos",systemImage:"photo.on.rectangle") }
                VStack(alignment:.leading,spacing:12) {
                    Text("CAPTURE REPORT").font(.caption.bold()).tracking(1.2).foregroundStyle(Color.signal)
                    Text(item.note).font(.body).fixedSize(horizontal:false,vertical:true)
                    Divider()
                    if !item.size.isEmpty { LabeledContent("Output",value:item.size).monospacedDigit() }
                    LabeledContent("Saved",value:item.date.formatted())
                    LabeledContent("PHOTERYN",value:item.version)
                    Text(item.stem).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                .font(.subheadline).textSelection(.enabled).padding(16)
                .frame(maxWidth:.infinity,alignment:.leading)
                .background(Color(white:0.09),in:RoundedRectangle(cornerRadius:18))

                Text("Gallery shows local previews. Inspect the full files in Photos for sharpness, colour and HDR.")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding()
        }.navigationTitle(item.mode).navigationBarTitleDisplayMode(.inline)
    }
}

private struct Gallery: View {
    @ObservedObject var camera: Camera
    @Environment(\.dismiss) private var dismiss
    @State private var items: [CaptureEntry] = []
    @State private var message = ""
    @AppStorage("photeryn.history") private var history = true
    var body: some View {
        NavigationStack {
            List {
                if camera.hasRecovery || camera.busy {
                    Section("Earlier capture") {
                        if camera.busy { ProgressView() }
                        else { Button("Retry pending save to Photos") { camera.retrySave() } }
                        if !camera.status.isEmpty { Text(camera.status).font(.footnote) }
                    }
                }
                if items.isEmpty {
                    ContentUnavailableView("No captures yet",systemImage:"photo.on.rectangle",
                        description:Text(history ? "New photos and recordings appear here after saving to Photos." : "Turn on Gallery history in Settings to record new captures."))
                } else {
                    Section {
                        ForEach(items) { item in
                            NavigationLink { Review(item:item) } label: {
                                HStack(spacing:14) {
                                    HistoryPreview(url:item.path(".jpg"),side:180)
                                        .frame(width:68,height:68).background(.black,in:RoundedRectangle(cornerRadius:8))
                                    VStack(alignment:.leading,spacing:4) {
                                        Text(item.mode).font(.headline)
                                        Text(item.date.formatted()).font(.caption).foregroundStyle(.secondary)
                                        Text(item.size.isEmpty ? item.note : item.size).font(.caption.monospaced())
                                        if item.mode == "Macro Stack" || item.mode == "Studio" {
                                            Text(item.note).font(.caption).foregroundStyle(Color.signal).lineLimit(3)
                                        }
                                    }
                                }
                            }
                        }.onDelete { offsets in
                            do { for i in offsets { try items[i].remove() } }
                            catch { message = "Some previews could not be removed." }
                            items = CaptureEntry.list()
                        }
                    } footer: {
                        Text("Swipe to remove local history. Your files in Photos stay untouched.")
                    }
                }
                if !message.isEmpty { Text(message) }
            }.navigationTitle("Gallery")
            .toolbar { Button("Done") { dismiss() } }
            .task(id:camera.busy) {
                let updated = await Task.detached { CaptureEntry.list() }.value
                if !Task.isCancelled { items = updated }
            }
        }
    }
}

private struct CameraSettings: View {
    @AppStorage("photeryn.cropPreview15") private var fillFinder = false
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var camera: Camera
    @AppStorage("photeryn.captureLog") private var captureLog = ""
    @AppStorage("photeryn.look") private var look = RenderLook.natural.rawValue
    @AppStorage("photeryn.wideSweep") private var wideSweep = false
    @AppStorage("photeryn.fullFrame") private var fullFrame = true
    @AppStorage("photeryn.metal") private var metal = false
    @AppStorage("photeryn.studioCount") private var studioCount = 4
    @AppStorage("photeryn.handheld") private var handheld = false
    @AppStorage("photeryn.detail") private var detail = true
    @AppStorage("photeryn.singleDetail15") private var singleDetail = true
    @AppStorage("photeryn.history") private var history = true
    @AppStorage("photeryn.planes") private var planes = 9
    @AppStorage("photeryn.keepAnchor") private var keep = true
    @AppStorage("photeryn.grid") private var grid = false
    @AppStorage("photeryn.level") private var level = false
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing:12) {
                        Image("BrandMark").resizable().scaledToFit().frame(width:38,height:38)
                        VStack(alignment:.leading,spacing:4) {
                            Text("PHOTERYN").font(.headline).tracking(1.5)
                            Text("Version " + CaptureEntry.buildLabel).font(.footnote.monospaced())
                                .foregroundStyle(.secondary).textSelection(.enabled)
                            if let step = CaptureCheckpoint.interruptedSetup ?? CaptureCheckpoint.previous {
                                Text("Last interrupted step\n" + step)
                                    .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                    }.padding(.vertical,4)
                }
                Section {
                    NavigationLink("Capture log") {
                        ScrollView {
                            Text(captureLog.isEmpty ? (CaptureCheckpoint.interruptedSetup ?? "No events recorded yet.") : captureLog).font(.caption.monospaced()).textSelection(.enabled).padding()
                        }.navigationTitle("Capture log").toolbar {
                            ShareLink(item:(CaptureCheckpoint.interruptedSetup ?? "") + "\n" + captureLog) { Image(systemName:"square.and.arrow.up") }
                        }
                    }
                }
                Section {
                    if !camera.video && !camera.sizes.isEmpty { PhotoSizes(camera:camera) }
                    Toggle("Detail processing · single shots",isOn:$singleDetail)
                    Toggle("Develop stacks",isOn:$detail)
                    if detail || singleDetail {
                        Picker("Colour",selection:$look) {
                            ForEach(RenderLook.allCases,id:\.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                        }
                    }
                } header: { Text("Image quality") } footer: {
                    Text("Single shots save the native file first. Detail develops a full-size 16-bit PNG for HEIF and JPEG. 24 MP uses deferred processing in Photos without a second PNG. Maximum requests the largest eligible size. Light, zoom and flash can affect delivery. RAW, manual exposure and stacks use separate size limits.")
                }
                Section {
                    Toggle("Keep full frame",isOn:$fullFrame)
                    Toggle("Wider Auto focus sweep",isOn:$wideSweep)
                    Text("Studio exposures")
                    Picker("Studio exposures",selection:$studioCount) {
                        ForEach([4,8,12],id:\.self) { Text("\($0)").tag($0) }
                    }.pickerStyle(.segmented)
                    Toggle("Metal fusion · Beta",isOn:$metal)
                } header: { Label("Studio & Macro Stack",systemImage:"square.stack.3d.up") } footer: {
                    Text("Wider sweep extends 5 and 7 frame Auto stacks. Keep full frame restores edges from the first photo. Studio takes 4, 8 or 12 exposures, reduced to 3 in Low Power Mode or serious heat. Longer bursts suit still subjects. Metal uses more memory and falls back to CPU when unavailable.")
                }
                Section {
                    Toggle("Handheld Macro",isOn:$handheld)
                    Picker("Marked focus range",selection:$planes) {
                        ForEach([5,9,15],id:\.self) { count in Text("\(count) planes").tag(count) }
                    }
                } header: { Text("Macro Focus Stack") } footer: {
                    Text("Handheld Macro requests Balanced capture for a faster stack. Leave it off for Quality. Auto selects the range and frame count. To set the range, tap a detail, wait for focus and choose Mark A. Repeat at a second depth for Mark B.")
                }
                Section {
                    Toggle("Save first JPEG too",isOn:$keep)
                    Toggle("Gallery history",isOn:$history)
                    LabeledContent("Auto-save",value:"Photos")
                } header: { Text("Files") } footer: {
                    Text("Stacks can keep the first exposure alongside the result. Large captures need temporary disk space. Gallery keeps local previews and capture notes until removed, even if you delete the photo in Photos.")
                }
                Section {
                    Toggle("Crop preview to fill screen",isOn:$fillFinder)
                    Toggle("Grid",isOn:$grid)
                    Toggle("Horizon level",isOn:$level)
                } header: { Text("Viewfinder") } footer: {
                    Text("The whole camera frame is visible by default. Cropping fills the display without changing the saved image. Open Gate guides use the complete frame.")
                }
                Section {
                    if let url = URL(string:UIApplication.openSettingsURLString) {
                        Link("Camera and Photos permissions",destination:url)
                    }
                }
            }.navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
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
                    if !stack { Stepper(columns == 1 ? "1 column" : "\(columns) columns",value:$columns,in:1...max(2,picks.count)) }
                    Text(stack ? "Keep the camera fixed. Choose shots of the same scene with focus moving from near to far." : "Overlap each shot by 25-40%. Select left to right, starting each new row at the left. For a vertical strip use one column.")
                        .font(.callout).foregroundStyle(.secondary)
                    PhotosPicker(selection:$picks,maxSelectionCount:nil,selectionBehavior:.ordered,matching:.images,preferredItemEncoding:.current) {
                        Label(picks.isEmpty ? "Choose frames" : "\(picks.count) frames selected",systemImage:"photo.on.rectangle")
                    }
                    Button("Merge frames") { process() }
                        .disabled(picks.count < 2 || (!stack && picks.count % columns != 0))
                } footer: { Text("Use matching dimensions and complete rows. Large merges need free storage and can take several minutes.") }
                .disabled(busy)
                if busy { ProgressView(status) }
                else if !status.isEmpty { Text(status) }
                if let result,let preview {
                    Section("Output · Display P3 PNG") {
                        Image(uiImage:preview).resizable().scaledToFit()
                        Text(result.lastPathComponent).font(.caption.monospaced())
                        ShareLink(item:result) { Label("Export PNG",systemImage:"square.and.arrow.up") }
                    }
                }
            }
            .navigationTitle("Merge Lab")
            .navigationBarTitleDisplayMode(.inline)
            .tint(.signal)
            .toolbar { Button("Done"){ dismiss() }.disabled(busy) }
            .interactiveDismissDisabled(busy)
            .onChange(of:picks) { _,items in columns = min(columns,max(2,items.count)); clear() }
            .onChange(of:columns) { _,_ in clear() }
            .onChange(of:stack) { _,_ in clear() }
        }
        .toolbar(busy ? .hidden : .visible,for:.tabBar)
    }
    @MainActor func process() {
        clear(); busy = true
        Task {
            var urls:[URL] = []
            defer { busy = false; for url in urls { try? FileManager.default.removeItem(at:url) } }
            do {
                for item in picks {
                    status = "Loading \(urls.count+1) of \(picks.count)."
                    guard let data = try await item.loadTransferable(type:Data.self) else { throw Problem("Cannot load frame.") }
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    urls.append(url)
                    try await Task.detached { try data.write(to:url) }.value
                }
                status = "Aligning and blending."
                let files = urls, count = stack ? 0 : columns
                let url = try await Task.detached(priority:.userInitiated) { try Merge().run(files,columns:count) }.value
                let cg = try await Task.detached(priority:.userInitiated) {
                    guard let src = CGImageSourceCreateWithURL(url as CFURL,nil),
                          let image = CGImageSourceCreateThumbnailAtIndex(src,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:1400] as CFDictionary) else { throw Problem("Cannot read output.") }
                    return image
                }.value
                preview = UIImage(cgImage:cg); result = url; status = "Export before closing this sheet."
            } catch { status = error.localizedDescription }
        }
    }
}

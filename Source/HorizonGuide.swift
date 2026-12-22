import CoreMotion
import SwiftUI

// Deliberately independent of video output. The level never samples a photo.
private final class HorizonMotion: ObservableObject {
    private let manager = CMMotionManager()
    @Published var angle: Double?

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 20
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, self.manager.isDeviceMotionActive else { return }
            guard let g = motion?.gravity, hypot(g.x, g.y) > 0.22 else {
                self.angle = nil
                return
            }
            // Portrait and the two landscape axes differ by quarter turns.
            // Gravity projects down in SwiftUI's top-left coordinate system.
            let roll = atan2(-g.x, -g.y).remainder(dividingBy: .pi / 2)
            self.angle = abs(roll) <= .pi / 9 ? roll : nil
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        angle = nil
    }
    deinit { manager.stopDeviceMotionUpdates() }
}

struct HorizonGuide: View {
    @StateObject private var motion = HorizonMotion()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            if let angle = motion.angle {
                let aligned = abs(angle) < .pi / 360
                HStack(spacing: 78) {
                    Capsule().frame(width: 20, height: 2)
                    Capsule().frame(width: 20, height: 2)
                }
                Capsule().frame(width: 72, height: 2)
                    .rotationEffect(.radians(aligned ? 0 : angle))
            }
        }
        .foregroundStyle((motion.angle.map { abs($0) < .pi / 360 } ?? false)
                         ? Color.orange : Color.white)
        .shadow(color: .black.opacity(0.9), radius: 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: phase, initial: true) { _, state in
            if state == .active { motion.start() } else { motion.stop() }
        }
        .onDisappear { motion.stop() }
    }
}

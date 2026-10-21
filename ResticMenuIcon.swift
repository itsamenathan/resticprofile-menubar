import AppKit
import SwiftUI

struct ResticMenuIcon: View {
    enum State: String, CaseIterable {
        case enabled = "Enabled"
        case running = "Running"
        case paused = "Paused"
        case mixed = "Some paused"
        case unknown = "Unavailable"
        case failed = "Failed"

        static func resolve(jobCount: Int, pausedCount: Int, hasFailure: Bool, hasUnknownStatus: Bool, isRunning: Bool) -> State {
            if hasFailure { return .failed }
            if jobCount == 0 || hasUnknownStatus { return .unknown }
            if pausedCount == jobCount { return .paused }
            if pausedCount > 0 { return .mixed }
            return isRunning ? .running : .enabled
        }
    }
    let state: State

    var body: some View {
        Image(nsImage: Self.makeImage(state: state))
        .renderingMode(state == .mixed || state == .paused || state == .failed ? .original : .template)
        .frame(width: 32, height: 18)
        .accessibilityLabel("Restic · \(state.rawValue)")
    }

    static func makeImage(state: State) -> NSImage {
        let colored = state == .mixed || state == .paused || state == .failed
        let color: NSColor = state == .failed ? .systemRed : colored ? .systemOrange : .black
        let image = NSImage(size: NSSize(width: 32, height: 18), flipped: false) { _ in
            func draw(_ name: String, in rect: NSRect) {
                let mask = NSImage(size: rect.size, flipped: false) { bounds in
                    guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                        .withSymbolConfiguration(.init(pointSize: bounds.height, weight: .medium)) else { return false }
                    let scale = min(bounds.width / symbol.size.width, bounds.height / symbol.size.height)
                    let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
                    symbol.draw(in: NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height))
                    color.setFill()
                    bounds.fill(using: .sourceIn)
                    return true
                }
                mask.draw(in: rect)
            }
            if state == .paused {
                draw("pause.circle.fill", in: NSRect(x: 7, y: 0, width: 18, height: 18))
            } else {
                let accessory: String?
                switch state {
                case .mixed: accessory = "pause.fill"
                case .failed: accessory = "exclamationmark"
                case .unknown: accessory = "questionmark"
                case .running: accessory = "arrow.triangle.2.circlepath"
                default: accessory = nil
                }
                draw(ResticBrand.symbol, in: NSRect(x: accessory == nil ? 5 : 0, y: 1, width: 22, height: 16))
                if let accessory { draw(accessory, in: NSRect(x: 24, y: 3, width: 8, height: 12)) }
            }
            return true
        }
        image.isTemplate = !colored
        image.accessibilityDescription = "Restic · \(state.rawValue)"
        return image
    }
}

import AppKit
import SwiftUI
import PlatinumKit

/// Shared editor for Apple / Bandai Pippin AppleJack keyboard and physical
/// game-controller bindings, reused by Get Info -> Controls and the Setup Wizard.
@MainActor
struct PippinControlsEditorView: View {
    @Binding var controls: PippinControlConfig

    @State private var capturingKeyButton: PippinButton?
    @State private var capturingGamepadButton: PippinButton?
    @State private var keyMonitor: Any?
    @ObservedObject private var controllerManager = PippinControllerManager.shared

    private static let sensitivityOptions: [(Double, String)] = [
        (0.5,  "0.5× (Slow)"),
        (0.75, "0.75×"),
        (1.0,  "1.0× (Default)"),
        (1.5,  "1.5×"),
        (2.0,  "2.0× (Fast)"),
        (2.5,  "2.5×"),
    ]

    private var stickSensitivityBinding: Binding<Double> {
        Binding(
            get: {
                let current = controls.stickSensitivity
                return Self.sensitivityOptions.min(by: { abs($0.0 - current) < abs($1.0 - current) })?.0 ?? 1.0
            },
            set: { value in
                controls.stickSensitivity = value
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                PlatinumCheckbox("Map keyboard keys", isOn: $controls.keyboardMappingEnabled)
                PlatinumCheckbox("Enable game controller", isOn: $controls.gamepadEnabled)
            }
            HStack(spacing: 8) {
                Text("Controller:").platinumText(.small)
                Text(controllerManager.connectedControllerNames.isEmpty
                     ? "No game controller connected (pair via Bluetooth or USB)"
                     : controllerManager.connectedControllerNames.joined(separator: ", "))
                    .platinumText(.detail)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            HStack(spacing: 8) {
                Text("Sticks:").platinumText(.small)
                PlatinumPopUp(selection: $controls.stickMode,
                              options: PippinStickMode.allCases.map { ($0, $0.label) },
                              width: 230)
                Text("Speed:").platinumText(.small)
                PlatinumPopUp(selection: stickSensitivityBinding,
                              options: Self.sensitivityOptions,
                              width: 118)
            }

            HStack(spacing: 8) {
                Text("AppleJack Button").platinumText(.small).frame(width: 128, alignment: .leading)
                Text("Keyboard Key").platinumText(.small).frame(width: 126, alignment: .leading)
                Text("Game Controller").platinumText(.small)
                Spacer()
            }
            .foregroundStyle(Platinum.dimText.color)
            .padding(.top, 2)

            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(PippinButton.allCases) { button in
                        controlMappingRow(for: button)
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: .infinity)
            .padding(6)
            .background(Color.white)
            .overlay(Rectangle().stroke(Platinum.gray94.color, lineWidth: 1))

            HStack {
                Text("Mapped keys send AppleJack buttons; mouse/trackpad moves trackball; other keys type normally.")
                    .platinumText(.detail)
                    .lineLimit(1)
                Spacer()
                PlatinumButton("Reset Defaults") {
                    stopAllCaptures()
                    controls = .defaultConfig
                }
            }
        }
        .onDisappear { stopAllCaptures() }
    }

    private func controlMappingRow(for button: PippinButton) -> some View {
        let isCapturingKey = capturingKeyButton == button
        let isCapturingGamepad = capturingGamepadButton == button
        let currentKeyLabel = controls.keyCode(for: button).map(PippinControlConfig.keyLabel(for:)) ?? "None"
        let gamepadBinding = Binding<PippinGamepadInput?>(
            get: { controls.gamepadInput(for: button) },
            set: { next in
                var updated = controls
                updated.setGamepadInput(next, for: button)
                controls = updated
            }
        )
        let gamepadOptions: [(PippinGamepadInput?, String)] =
            [(nil, "None")] + PippinGamepadInput.allCases.map { ($0, $0.label) }

        return HStack(spacing: 6) {
            HStack(spacing: 5) {
                if let rgb = button.accentRGB {
                    Circle()
                        .fill(Color(red: Double((rgb >> 16) & 0xFF) / 255.0,
                                    green: Double((rgb >> 8) & 0xFF) / 255.0,
                                    blue: Double(rgb & 0xFF) / 255.0))
                        .frame(width: 8, height: 8)
                        .overlay(Circle().stroke(Color.black.opacity(0.45), lineWidth: 0.75))
                } else {
                    Color.clear.frame(width: 8, height: 8)
                }
                Text(button.label).platinumText(.small).lineLimit(1)
            }
            .frame(width: 124, alignment: .leading)

            HStack(spacing: 4) {
                PlatinumButton(isCapturingKey ? "Press key…" : currentKeyLabel, minWidth: 94) {
                    if isCapturingKey {
                        stopKeyCapture()
                    } else {
                        startKeyCapture(for: button)
                    }
                }
                .frame(width: 94, alignment: .leading)
                if controls.keyCode(for: button) != nil {
                    PlatinumButton("×", minWidth: 24) {
                        var updated = controls
                        updated.setKeyCode(nil, for: button)
                        controls = updated
                    }
                }
            }
            .frame(width: 126, alignment: .leading)

            PlatinumPopUp(selection: gamepadBinding, options: gamepadOptions, width: 150)

            if !controllerManager.connectedControllerNames.isEmpty {
                PlatinumButton(isCapturingGamepad ? "Press…" : "Set", minWidth: 44) {
                    if isCapturingGamepad {
                        stopGamepadCapture()
                    } else {
                        startGamepadCapture(for: button)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func startKeyCapture(for button: PippinButton) {
        stopAllCaptures()
        capturingKeyButton = button
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc cancels without binding
                stopKeyCapture()
                return nil
            }
            var updated = controls
            updated.setKeyCode(event.keyCode, for: button)
            controls = updated
            stopKeyCapture()
            return nil
        }
    }

    private func stopKeyCapture() {
        capturingKeyButton = nil
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func startGamepadCapture(for button: PippinButton) {
        stopAllCaptures()
        capturingGamepadButton = button
        controllerManager.beginGamepadCapture { capturedInput in
            var updated = controls
            updated.setGamepadInput(capturedInput, for: button)
            controls = updated
            capturingGamepadButton = nil
        }
    }

    private func stopGamepadCapture() {
        capturingGamepadButton = nil
        controllerManager.cancelGamepadCapture()
    }

    func stopAllCaptures() {
        stopKeyCapture()
        stopGamepadCapture()
    }
}

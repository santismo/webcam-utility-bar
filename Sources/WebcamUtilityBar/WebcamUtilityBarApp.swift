@preconcurrency import AVFoundation
import SwiftUI

@main
struct WebcamUtilityBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = CameraControlModel()

    var body: some Scene {
        MenuBarExtra {
            CameraControlView(model: model)
                .frame(width: 420)
        } label: {
            Image(systemName: "camera.aperture")
        }
        .menuBarExtraStyle(.window)

        Window("Webcam Preview", id: "preview") {
            PreviewWindow(model: model)
                .frame(minWidth: 980, minHeight: 600)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }
}

@MainActor
final class CameraControlModel: ObservableObject {
    @Published private(set) var devices: [AVCaptureDevice] = []
    @Published var selectedDeviceID = ""
    @Published var focusPosition: Double = 0.5
    @Published var autoFocusEnabled = true
    @Published var status = "Requesting camera access..."
    @Published private(set) var session = AVCaptureSession()
    @Published private(set) var isPreviewRunning = false
    @Published private(set) var uvcAvailable = false
    @Published private(set) var controls: [UVCControl] = []

    private let selectedDeviceKey = "WebcamUtilityBar.selectedDeviceID"
    private let focusKey = "WebcamUtilityBar.focusPosition"
    private let autoFocusKey = "WebcamUtilityBar.autoFocusEnabled"
    private var sessionQueue = DispatchQueue(label: "WebcamUtilityBar.session")

    var selectedDevice: AVCaptureDevice? {
        devices.first(where: { $0.uniqueID == selectedDeviceID })
    }

    var selectedDeviceName: String {
        selectedDevice?.localizedName ?? "No camera"
    }

    init() {
        selectedDeviceID = UserDefaults.standard.string(forKey: selectedDeviceKey) ?? ""
        focusPosition = UserDefaults.standard.object(forKey: focusKey) as? Double ?? 0.5
        autoFocusEnabled = UserDefaults.standard.object(forKey: autoFocusKey) as? Bool ?? true
        uvcAvailable = Self.uvcUtilURL() != nil

        Task {
            await requestAccessAndRefresh()
        }
    }

    func requestAccessAndRefresh() async {
        let allowed = await AVCaptureDevice.requestAccess(for: .video)
        guard allowed else {
            status = "Camera access denied. Enable it in System Settings > Privacy & Security > Camera."
            return
        }

        refreshDevices()
        applyCurrentSettings()
    }

    func refreshDevices() {
        devices = AVCaptureDevice.devices(for: .video)
        if !devices.contains(where: { $0.uniqueID == selectedDeviceID }) {
            if let rewby = devices.first(where: { $0.localizedName.localizedCaseInsensitiveContains("rewby") }) {
                selectedDeviceID = rewby.uniqueID
            } else {
                selectedDeviceID = devices.first?.uniqueID ?? ""
            }
        }

        uvcAvailable = Self.uvcUtilURL() != nil
        status = selectedDevice.map { "Selected \($0.localizedName)." } ?? "No webcam found."
        loadControls()
    }

    func selectDevice(_ id: String) {
        selectedDeviceID = id
        UserDefaults.standard.set(id, forKey: selectedDeviceKey)
        if isPreviewRunning {
            configurePreviewSession()
        }
        loadControls()
        applyCurrentSettings()
    }

    func startPreview() {
        guard !isPreviewRunning else { return }
        isPreviewRunning = true
        configurePreviewSession()
    }

    func stopPreview() {
        guard isPreviewRunning else { return }
        isPreviewRunning = false
        let session = session
        sessionQueue.async {
            session.stopRunning()
            session.beginConfiguration()
            session.inputs.forEach { session.removeInput($0) }
            session.commitConfiguration()
        }
    }

    func setAutoFocus(_ enabled: Bool) {
        autoFocusEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: autoFocusKey)
        applyCurrentSettings()
    }

    func setFocusPosition(_ value: Double) {
        focusPosition = min(1, max(0, value))
        UserDefaults.standard.set(focusPosition, forKey: focusKey)
        guard !autoFocusEnabled else { return }
        applyManualFocus()
    }

    func oneShotAutoFocus() {
        let previousAutoFocus = autoFocusEnabled
        runUVCSet(control: "auto-focus", value: "1")
        status = "One-shot autofocus triggered."

        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            await MainActor.run {
                guard let self else { return }
                if !previousAutoFocus {
                    self.syncManualFocusFromCamera()
                }
                self.runUVCSet(control: "auto-focus", value: previousAutoFocus ? "1" : "0")
                self.status = previousAutoFocus
                    ? "One-shot autofocus complete. Autofocus restored on."
                    : "One-shot autofocus complete. Focus position held."
            }
        }
    }

    func applyCurrentSettings() {
        UserDefaults.standard.set(selectedDeviceID, forKey: selectedDeviceKey)
        if autoFocusEnabled {
            runUVCSet(control: "auto-focus", value: "1")
        } else {
            runUVCSet(control: "auto-focus", value: "0")
            applyManualFocus()
        }
    }

    func resetSettings() {
        for control in controls {
            runUVCSet(control: control.name, value: "default")
        }
        loadControls()
        if let focus = controls.first(where: { $0.name == "focus-abs" }) {
            focusPosition = focus.normalizedValue
        }
        if let autoFocus = controls.first(where: { $0.name == "auto-focus" }) {
            autoFocusEnabled = autoFocus.boolValue
        }
        status = "Reset supported webcam controls to defaults."
    }

    func setControl(_ control: UVCControl, normalizedValue: Double) {
        let clamped = min(1, max(0, normalizedValue))
        runUVCSet(control: control.name, value: String(format: "%.4f", clamped))
        updateControl(control.name) { item in
            item.current = item.minimum + clamped * (item.maximum - item.minimum)
        }
        if control.name == "focus-abs" {
            focusPosition = clamped
        }
    }

    func setBooleanControl(_ control: UVCControl, enabled: Bool) {
        runUVCSet(control: control.name, value: enabled ? "1" : "0")
        updateControl(control.name) { item in
            item.current = enabled ? 1 : 0
        }
        if control.name == "auto-focus" {
            autoFocusEnabled = enabled
        }
    }

    func openUVCInfo() {
        guard let device = selectedDevice else { return }
        let output = runUVC(arguments: ["-I", "0", "-c"])
        status = output.isEmpty ? "No UVC controls returned for \(device.localizedName)." : output
    }

    private func applyManualFocus() {
        runUVCSet(control: "focus-abs", value: String(format: "%.4f", focusPosition))
        if let focus = controls.first(where: { $0.name == "focus-abs" }) {
            updateControl(focus.name) { item in
                item.current = item.minimum + focusPosition * (item.maximum - item.minimum)
            }
        }
    }

    private func syncManualFocusFromCamera() {
        guard let focus = controls.first(where: { $0.name == "focus-abs" }) else { return }
        let detail = runUVC(arguments: ["-I", "0", "-S", focus.name])
        guard let current = parseNumber("current-value", in: detail) else { return }
        updateControl(focus.name) { item in
            item.current = current
        }
        if let updatedFocus = controls.first(where: { $0.name == "focus-abs" }) {
            focusPosition = updatedFocus.normalizedValue
            UserDefaults.standard.set(focusPosition, forKey: focusKey)
        }
    }

    private func loadControls() {
        guard uvcAvailable else {
            controls = []
            return
        }

        let listOutput = runUVC(arguments: ["-I", "0", "-c"])
        let availableNames = Set(listOutput
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains("UVC controls") })

        var loaded: [UVCControl] = []
        for definition in UVCControlDefinition.all where availableNames.contains(definition.name) {
            let detail = runUVC(arguments: ["-I", "0", "-S", definition.name])
            let parsed = UVCControl(
                name: definition.name,
                label: definition.label,
                kind: definition.kind,
                minimum: parseNumber("minimum", in: detail) ?? 0,
                maximum: parseNumber("maximum", in: detail) ?? 1,
                step: parseNumber("step-size", in: detail) ?? 1,
                defaultValue: parseBool("default-value", in: detail).map { $0 ? 1 : 0 } ?? parseNumber("default-value", in: detail) ?? 0,
                current: parseBool("current-value", in: detail).map { $0 ? 1 : 0 } ?? parseNumber("current-value", in: detail) ?? 0
            )
            loaded.append(parsed)
        }

        controls = loaded
        if let focus = loaded.first(where: { $0.name == "focus-abs" }) {
            focusPosition = focus.normalizedValue
        }
        if let autoFocus = loaded.first(where: { $0.name == "auto-focus" }) {
            autoFocusEnabled = autoFocus.boolValue
        }
    }

    private func updateControl(_ name: String, update: (inout UVCControl) -> Void) {
        guard let index = controls.firstIndex(where: { $0.name == name }) else { return }
        update(&controls[index])
    }

    private func parseNumber(_ key: String, in text: String) -> Double? {
        guard let line = text.split(separator: "\n").first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("\(key):") }) else {
            return nil
        }
        let value = line.split(separator: ":", maxSplits: 1).dropFirst().joined(separator: ":")
            .trimmingCharacters(in: .whitespaces)
        return Double(value)
    }

    private func parseBool(_ key: String, in text: String) -> Bool? {
        guard let line = text.split(separator: "\n").first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("\(key):") }) else {
            return nil
        }
        let value = line.split(separator: ":", maxSplits: 1).dropFirst().joined(separator: ":")
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        if value == "true" { return true }
        if value == "false" { return false }
        return nil
    }

    private func configurePreviewSession() {
        guard isPreviewRunning else { return }
        let selectedID = selectedDeviceID
        let device = selectedDevice
        let session = session
        sessionQueue.async {
            session.stopRunning()
            session.beginConfiguration()
            session.sessionPreset = .high
            session.inputs.forEach { session.removeInput($0) }

            do {
                let inputDevice = device ?? AVCaptureDevice.devices(for: .video).first(where: { $0.uniqueID == selectedID })
                if let inputDevice {
                    let input = try AVCaptureDeviceInput(device: inputDevice)
                    if session.canAddInput(input) {
                        session.addInput(input)
                    }
                }
                session.commitConfiguration()
                session.startRunning()
            } catch {
                session.commitConfiguration()
            }
        }
    }

    private func runUVCSet(control: String, value: String) {
        guard let device = selectedDevice else {
            status = "No selected camera."
            return
        }
        guard Self.uvcUtilURL() != nil else {
            status = "UVC helper is missing, so focus controls cannot be sent."
            uvcAvailable = false
            return
        }

        let output = runUVC(arguments: ["-I", "0", "-s", "\(control)=\(value)"])
        if output.localizedCaseInsensitiveContains("error") {
            status = output
        } else {
            status = "\(control) set to \(value) for \(device.localizedName)."
        }
    }

    private func runUVC(arguments: [String]) -> String {
        guard let helper = Self.uvcUtilURL() else { return "" }
        let process = Process()
        process.executableURL = helper
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        } catch {
            return "Could not run UVC helper: \(error.localizedDescription)"
        }
    }

    private nonisolated static func uvcUtilURL() -> URL? {
        if let bundled = Bundle.main.url(forResource: "uvc-util", withExtension: nil) {
            return bundled
        }
        let candidates = [
            "/opt/homebrew/bin/uvc-util",
            "/usr/local/bin/uvc-util"
        ]
        return candidates.map(URL.init(fileURLWithPath:)).first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
    }
}

struct UVCControl: Identifiable, Equatable {
    enum Kind {
        case slider
        case toggle
        case stepped
    }

    var id: String { name }
    let name: String
    let label: String
    let kind: Kind
    var minimum: Double
    var maximum: Double
    var step: Double
    var defaultValue: Double
    var current: Double

    var normalizedValue: Double {
        guard maximum > minimum else { return 0 }
        return min(1, max(0, (current - minimum) / (maximum - minimum)))
    }

    var boolValue: Bool {
        current != 0
    }

    var valueLabel: String {
        switch kind {
        case .toggle:
            return boolValue ? "On" : "Off"
        case .slider, .stepped:
            return String(format: "%.0f", current)
        }
    }
}

struct UVCControlDefinition {
    let name: String
    let label: String
    let kind: UVCControl.Kind

    static let all: [UVCControlDefinition] = [
        UVCControlDefinition(name: "auto-focus", label: "Autofocus", kind: .toggle),
        UVCControlDefinition(name: "focus-abs", label: "Focus", kind: .slider),
        UVCControlDefinition(name: "brightness", label: "Brightness", kind: .slider),
        UVCControlDefinition(name: "contrast", label: "Contrast", kind: .slider),
        UVCControlDefinition(name: "saturation", label: "Saturation", kind: .slider),
        UVCControlDefinition(name: "hue", label: "Hue", kind: .slider),
        UVCControlDefinition(name: "sharpness", label: "Sharpness", kind: .slider),
        UVCControlDefinition(name: "gamma", label: "Gamma", kind: .slider),
        UVCControlDefinition(name: "gain", label: "Gain", kind: .slider),
        UVCControlDefinition(name: "auto-exposure-mode", label: "Auto Exposure", kind: .stepped),
        UVCControlDefinition(name: "exposure-time-abs", label: "Exposure", kind: .slider),
        UVCControlDefinition(name: "auto-white-balance-temp", label: "Auto White Balance", kind: .toggle),
        UVCControlDefinition(name: "white-balance-temp", label: "White Balance", kind: .slider),
        UVCControlDefinition(name: "backlight-compensation", label: "Backlight", kind: .slider),
        UVCControlDefinition(name: "zoom-abs", label: "Zoom", kind: .slider),
        UVCControlDefinition(name: "roll-abs", label: "Roll", kind: .slider),
        UVCControlDefinition(name: "power-line-frequency", label: "Power Line", kind: .stepped)
    ]
}

struct CameraControlView: View {
    @ObservedObject var model: CameraControlModel
    @Environment(\.openWindow) private var openWindow
    var opaqueBackground = false
    var showsPreviewButton = true

    private let actionColumns = [
        GridItem(.adaptive(minimum: 92), spacing: 8)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Webcam Utility Bar")
                    .font(.headline)
                Spacer()
                Button {
                    model.refreshDevices()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh cameras")
            }

            Picker("Camera", selection: Binding(
                get: { model.selectedDeviceID },
                set: { model.selectDevice($0) }
            )) {
                ForEach(model.devices, id: \.uniqueID) { device in
                    Text(device.localizedName).tag(device.uniqueID)
                }
            }

            Toggle("Autofocus", isOn: Binding(
                get: { model.autoFocusEnabled },
                set: { model.setAutoFocus($0) }
            ))
            .disabled(!model.uvcAvailable)

            HStack {
                Text("Manual Focus")
                Slider(value: Binding(
                    get: { model.focusPosition },
                    set: { model.setFocusPosition($0) }
                ), in: 0...1)
                Text("\(Int(model.focusPosition * 100))")
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 28, alignment: .trailing)
            }
            .disabled(model.autoFocusEnabled || !model.uvcAvailable)

            LazyVGrid(columns: actionColumns, alignment: .leading, spacing: 8) {
                if showsPreviewButton {
                    Button("Preview") {
                        openWindow(id: "preview")
                    }
                    .frame(maxWidth: .infinity)
                }

                Button("One-Shot AF") {
                    model.oneShotAutoFocus()
                }
                .disabled(!model.uvcAvailable)
                .frame(maxWidth: .infinity)

                Button("Apply") {
                    model.applyCurrentSettings()
                }
                .disabled(!model.uvcAvailable)
                .frame(maxWidth: .infinity)

                Button("Reset") {
                    model.resetSettings()
                }
                .disabled(!model.uvcAvailable)
                .frame(maxWidth: .infinity)

                Button("Quit") {
                    NSApp.terminate(nil)
                }
                .frame(maxWidth: .infinity)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text("Camera Controls")
                    .font(.subheadline.weight(.semibold))

                ForEach(model.controls) { control in
                    UVCControlRow(control: control, model: model)
                }
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(model.uvcAvailable ? Color.green : Color.gray.opacity(0.5))
                    .frame(width: 7, height: 7)
                Text(model.uvcAvailable ? "UVC helper ready" : "UVC helper unavailable")
                    .font(.caption)
                Spacer()
                Button("List Controls") {
                    model.openUVCInfo()
                }
                .buttonStyle(.borderless)
                .disabled(!model.uvcAvailable)
            }

            Text(model.status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(6)
            }
            .padding(16)
        }
        .background(opaqueBackground ? Color(nsColor: .windowBackgroundColor) : Color.clear)
    }
}

struct UVCControlRow: View {
    let control: UVCControl
    @ObservedObject var model: CameraControlModel

    var body: some View {
        switch control.kind {
        case .toggle:
            Toggle(control.label, isOn: Binding(
                get: { control.boolValue },
                set: { model.setBooleanControl(control, enabled: $0) }
            ))
        case .slider, .stepped:
            HStack(spacing: 8) {
                Text(control.label)
                    .frame(width: 112, alignment: .leading)
                Slider(value: Binding(
                    get: { control.normalizedValue },
                    set: { model.setControl(control, normalizedValue: $0) }
                ), in: 0...1)
                Text(control.valueLabel)
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 44, alignment: .trailing)
            }
            .font(.caption)
        }
    }
}

struct PreviewWindow: View {
    @ObservedObject var model: CameraControlModel

    var body: some View {
        HStack(spacing: 0) {
            CameraPreview(session: model.session)
                .frame(minWidth: 560, minHeight: 420)

            Divider()

            CameraControlView(model: model, opaqueBackground: true, showsPreviewButton: false)
                .frame(width: 400)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            model.startPreview()
        }
        .onDisappear {
            model.stopPreview()
        }
    }
}

struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> PreviewHostView {
        let view = PreviewHostView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateNSView(_ nsView: PreviewHostView, context: Context) {
        nsView.previewLayer.session = session
    }

    static func dismantleNSView(_ nsView: PreviewHostView, coordinator: ()) {
        nsView.previewLayer.session = nil
    }
}

final class PreviewHostView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override func makeBackingLayer() -> CALayer {
        AVCaptureVideoPreviewLayer()
    }

    var previewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }
}

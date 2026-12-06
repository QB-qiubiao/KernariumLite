// SPDX-License-Identifier: GPL-2.0-or-later

import AndariumCore
import PhotosUI
import SwiftUI
import UIKit

// MARK: - Virtual Location Store

@MainActor
@Observable
final class VirtualLocationStore {
    static let shared = VirtualLocationStore()

    private enum Keys {
        static let enabled = "virtualLocationEnabled"
        static let latitude = "virtualLocationWgs84Lat"
        static let longitude = "virtualLocationWgs84Lon"
    }

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            onUpdate?()
        }
    }

    /// Stored in WGS-84 for direct injection into Virtio GNSS (/dev/gnssN).
    var latitude: Double {
        didSet {
            UserDefaults.standard.set(latitude, forKey: Keys.latitude)
        }
    }

    var longitude: Double {
        didSet {
            UserDefaults.standard.set(longitude, forKey: Keys.longitude)
        }
    }

    @ObservationIgnored var onUpdate: (@MainActor () -> Void)?

    private init() {
        let defaults = UserDefaults.standard
        self.isEnabled = defaults.bool(forKey: Keys.enabled)
        if defaults.object(forKey: Keys.latitude) != nil {
            self.latitude = defaults.double(forKey: Keys.latitude)
            self.longitude = defaults.double(forKey: Keys.longitude)
        } else {
            // Default: Tiananmen Square (WGS-84)
            self.latitude = 39.9087
            self.longitude = 116.3975
        }
    }

    func setWgs84Coordinate(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
        self.isEnabled = true
        onUpdate?()
    }

    /// The fix the chosen coordinate makes, or nil when the coordinate is not a
    /// usable position: the reading-based initializer refuses one.
    func currentFix() -> LocationFix? {
        LocationFix(
            LocationReading(
                timestamp: Date(),
                latitude: latitude,
                longitude: longitude,
                altitude: 35.0,
                ellipsoidalAltitude: 35.0,
                horizontalAccuracy: 5.0,
                verticalAccuracy: 5.0,
                speed: 0.0,
                speedAccuracy: 0.5,
                course: 0.0,
                courseAccuracy: 5.0
            ),
            approximate: false
        )
    }
}

// MARK: - Virtual Camera Store

@MainActor
@Observable
final class VirtualCameraStore {
    static let shared = VirtualCameraStore()

    private enum Keys {
        static let enabled = "virtualCameraEnabled"
        static let imagePath = "virtualCameraImagePath"
        static let rotation = "virtualCameraRotation"
    }

    /// The picture is turned this many degrees clockwise: 0, 90, 180 or 270.
    /// Turning by 90 or 270 swaps the width and the height.
    private(set) var rotationDegrees: Int = 0

    /// It changes when the picture is replaced or turned, so that the preview
    /// reads the file again.
    private(set) var photoRevision: Int = 0

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            syncRuntimeOverride()
        }
    }

    private(set) var imagePath: String? {
        didSet {
            syncRuntimeOverride()
        }
    }

    var previewImage: UIImage? {
        _ = photoRevision
        guard let imagePath, FileManager.default.fileExists(atPath: imagePath) else { return nil }
        return UIImage(contentsOfFile: imagePath)
    }

    private init() {
        let defaults = UserDefaults.standard
        self.isEnabled = defaults.bool(forKey: Keys.enabled)
        let rotation = defaults.integer(forKey: Keys.rotation)
        self.rotationDegrees = ((rotation % 360) + 360) % 360
        let savedPath = defaults.string(forKey: Keys.imagePath)
        if let savedPath, FileManager.default.fileExists(atPath: savedPath) {
            self.imagePath = savedPath
        } else {
            self.imagePath = nil
        }
        syncRuntimeOverride()
    }

    /// A picture was picked: the original is kept, and the turned one is what
    /// the runtime reads.
    func savePhotoData(_ data: Data) -> Bool {
        guard UIImage(data: data) != nil else { return false }
        do {
            let source = sourceStorageURL()
            try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: source, options: .atomic)
        } catch {
            return false
        }
        guard renderPhoto() else { return false }
        isEnabled = true
        return true
    }

    /// Another angle: the original is still there, so it is drawn again and the
    /// picture need not be picked anew.
    func setRotation(_ degrees: Int) {
        let value = ((degrees % 360) + 360) % 360
        guard value != rotationDegrees else { return }
        rotationDegrees = value
        UserDefaults.standard.set(value, forKey: Keys.rotation)
        _ = renderPhoto()
    }

    func clearPhoto() {
        if let imagePath {
            try? FileManager.default.removeItem(atPath: imagePath)
        }
        try? FileManager.default.removeItem(at: sourceStorageURL())
        self.imagePath = nil
        self.isEnabled = false
    }

    /// The original, turned upright and then by the angle that was chosen, is
    /// written as a JPEG. The runtime shows the file as it is (it reads no
    /// Exif direction and turns nothing), so the angle lives in the picture.
    @discardableResult
    private func renderPhoto() -> Bool {
        let source = sourceStorageURL()
        guard let data = try? Data(contentsOf: source), let image = UIImage(data: data) else { return false }
        let upright = normalizeOrientation(image)
        let turned = rotate(upright, degrees: rotationDegrees)
        guard let jpegData = turned.jpegData(compressionQuality: 0.92) else { return false }
        let url = photoStorageURL()
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpegData.write(to: url, options: .atomic)
            photoRevision += 1
            self.imagePath = url.path
            return true
        } catch {
            return false
        }
    }

    private func syncRuntimeOverride() {
        let defaults = UserDefaults.standard
        if isEnabled, let imagePath, FileManager.default.fileExists(atPath: imagePath) {
            defaults.set(imagePath, forKey: Keys.imagePath)
            setenv("KERNARIUM_VIRTUAL_CAMERA_IMAGE", imagePath, 1)
        } else {
            defaults.removeObject(forKey: Keys.imagePath)
            unsetenv("KERNARIUM_VIRTUAL_CAMERA_IMAGE")
        }
    }

    private func photoStorageURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("VirtualCamera/virtual_camera_photo.jpg")
    }

    /// The picture as it was picked: another angle is drawn from it, so the
    /// picture need not be picked again.
    private func sourceStorageURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("VirtualCamera/virtual_camera_source.dat")
    }

    private func normalizeOrientation(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    /// Turned clockwise by that many degrees: 90 and 270 swap the width and
    /// the height.
    private func rotate(_ image: UIImage, degrees: Int) -> UIImage {
        let value = ((degrees % 360) + 360) % 360
        guard value != 0 else { return image }
        let radians = Double(value) * .pi / 180.0
        var size = image.size
        if value == 90 || value == 270 {
            size = CGSize(width: image.size.height, height: image.size.width)
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            context.cgContext.translateBy(x: size.width / 2.0, y: size.height / 2.0)
            context.cgContext.rotate(by: radians)
            image.draw(in: CGRect(
                x: -image.size.width / 2.0, y: -image.size.height / 2.0,
                width: image.size.width, height: image.size.height))
        }
    }
}

// MARK: - Location Picker (coordinate input only)

/// The place is typed in, not picked on a map. A map would need MapKit's own
/// rendering process while a whole Android machine runs beside it, which is
/// what the system kills the app for; the coordinate is all this needs.
struct LocationPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = VirtualLocationStore.shared
    @State private var latText: String = ""
    @State private var lonText: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("WGS-84 坐标") {
                    HStack {
                        Text("纬度")
                        TextField("39.908700", text: $latText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("经度")
                        TextField("116.397500", text: $lonText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
            .navigationTitle("虚拟定位")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") { self.apply() }
                }
            }
            .onAppear { self.fill() }
        }
    }

    private func format(_ value: Double) -> String {
        String(format: "%.6f", value)
    }

    private func fill() {
        latText = format(store.latitude)
        lonText = format(store.longitude)
    }

    private func apply() {
        guard let lat = Double(latText), let lon = Double(lonText),
              lat >= -90, lat <= 90, lon >= -180, lon <= 180
        else {
            dismiss()
            return
        }
        store.setWgs84Coordinate(latitude: lat, longitude: lon)
        dismiss()
    }
}

// MARK: - Settings Section (Shared between Home & In-Session Settings)

struct VirtualGpsCameraSection: View {
    @State private var locationStore = VirtualLocationStore.shared
    @State private var cameraStore = VirtualCameraStore.shared
    @State private var showingMapPicker = false
    @State private var selectedPhotoItem: PhotosPickerItem?

    var body: some View {
        Section {
            Toggle(isOn: $locationStore.isEnabled) {
                Label("虚拟定位 (GPS)", systemImage: "location.viewfinder")
            }

            Button {
                showingMapPicker = true
            } label: {
                HStack {
                    Text("设置模拟坐标")
                    Spacer()
                    Text(String(format: "%.4f, %.4f", locationStore.latitude, locationStore.longitude))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $cameraStore.isEnabled) {
                Label("虚拟相机（相册图片）", systemImage: "photo.on.rectangle")
            }
            .disabled(cameraStore.imagePath == nil)

            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                HStack {
                    Text(cameraStore.imagePath == nil ? "从相册选择虚拟拍照图片" : "更换虚拟拍照图片")
                    Spacer()
                    if let uiImage = cameraStore.previewImage {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 36, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }
            }

            if cameraStore.imagePath != nil {
                Picker("图片旋转（顺时针）", selection: Binding(
                    get: { cameraStore.rotationDegrees },
                    set: { cameraStore.setRotation($0) })) {
                    Text("0° 不旋转").tag(0)
                    Text("90°").tag(90)
                    Text("180°").tag(180)
                    Text("270°").tag(270)
                }
                Button("清除虚拟图片", role: .destructive) {
                    cameraStore.clearPhoto()
                    selectedPhotoItem = nil
                }
            }
        } header: {
            Text("虚拟定位与虚拟相机")
        } footer: {
            Text("开启虚拟定位后，Android 客户机将直接接收填入的 WGS-84 坐标；开启虚拟相机并选择图片后，拍照与取景将输出所选照片（新开启相机或重启应用时生效）。照片可按顺时针 90° 旋转，用来对上真实相机出图的方向。")
        }
        .sheet(isPresented: $showingMapPicker) {
            LocationPickerSheet()
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    _ = cameraStore.savePhotoData(data)
                }
            }
        }
    }
}

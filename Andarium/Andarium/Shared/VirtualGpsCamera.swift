// SPDX-License-Identifier: GPL-2.0-or-later

import AndariumCore
import CoreLocation
import MapKit
import PhotosUI
import SwiftUI
import UIKit

// MARK: - Coordinate Conversion (BD-09 <-> GCJ-02 <-> WGS-84)

enum CoordinateTransform {
    private static let xPi = Double.pi * 3000.0 / 180.0
    private static let a = 6378245.0
    private static let ee = 0.00669342162296594323

    /// Converts Baidu BD-09 coordinates to GCJ-02 (Mars coordinates).
    static func bd09ToGcj02(latitude: Double, longitude: Double) -> (latitude: Double, longitude: Double) {
        let x = longitude - 0.0065
        let y = latitude - 0.006
        let z = sqrt(x * x + y * y) - 0.00002 * sin(y * xPi)
        let theta = atan2(y, x) - 0.000003 * cos(x * xPi)
        let gcjLon = z * cos(theta)
        let gcjLat = z * sin(theta)
        return (gcjLat, gcjLon)
    }

    /// Converts GCJ-02 coordinates to standard WGS-84 coordinates (used by Linux /dev/gnssN & Android GNSS).
    static func gcj02ToWgs84(latitude: Double, longitude: Double) -> (latitude: Double, longitude: Double) {
        if outOfChina(latitude: latitude, longitude: longitude) {
            return (latitude, longitude)
        }
        let d = delta(latitude: latitude, longitude: longitude)
        return (latitude - d.latitude, longitude - d.longitude)
    }

    /// Converts Baidu BD-09 directly to WGS-84.
    static func bd09ToWgs84(latitude: Double, longitude: Double) -> (latitude: Double, longitude: Double) {
        let gcj = bd09ToGcj02(latitude: latitude, longitude: longitude)
        return gcj02ToWgs84(latitude: gcj.latitude, longitude: gcj.longitude)
    }

    /// Converts WGS-84 to Baidu BD-09 for displaying on Baidu Map.
    static func wgs84ToBd09(latitude: Double, longitude: Double) -> (latitude: Double, longitude: Double) {
        let gcj = wgs84ToGcj02(latitude: latitude, longitude: longitude)
        let z = sqrt(gcj.longitude * gcj.longitude + gcj.latitude * gcj.latitude) + 0.00002 * sin(gcj.latitude * xPi)
        let theta = atan2(gcj.latitude, gcj.longitude) + 0.000003 * cos(gcj.longitude * xPi)
        return (z * sin(theta) + 0.006, z * cos(theta) + 0.0065)
    }

    static func wgs84ToGcj02(latitude: Double, longitude: Double) -> (latitude: Double, longitude: Double) {
        if outOfChina(latitude: latitude, longitude: longitude) {
            return (latitude, longitude)
        }
        let d = delta(latitude: latitude, longitude: longitude)
        return (latitude + d.latitude, longitude + d.longitude)
    }

    private static func outOfChina(latitude: Double, longitude: Double) -> Bool {
        longitude < 72.004 || longitude > 137.8347 || latitude < 0.8293 || latitude > 55.8271
    }

    private static func delta(latitude: Double, longitude: Double) -> (latitude: Double, longitude: Double) {
        var dLat = transformLat(x: longitude - 105.0, y: latitude - 35.0)
        var dLon = transformLon(x: longitude - 105.0, y: latitude - 35.0)
        let radLat = latitude / 180.0 * Double.pi
        var magic = sin(radLat)
        magic = 1 - ee * magic * magic
        let sqrtMagic = sqrt(magic)
        dLat = (dLat * 180.0) / ((a * (1 - ee)) / (magic * sqrtMagic) * Double.pi)
        dLon = (dLon * 180.0) / (a / sqrtMagic * cos(radLat) * Double.pi)
        return (dLat, dLon)
    }

    private static func transformLat(x: Double, y: Double) -> Double {
        var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * Double.pi) + 20.0 * sin(2.0 * x * Double.pi)) * 2.0 / 3.0
        ret += (20.0 * sin(y * Double.pi) + 40.0 * sin(y / 3.0 * Double.pi)) * 2.0 / 3.0
        ret += (160.0 * sin(y / 12.0 * Double.pi) + 320 * sin(y * Double.pi / 30.0)) * 2.0 / 3.0
        return ret
    }

    private static func transformLon(x: Double, y: Double) -> Double {
        var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * Double.pi) + 20.0 * sin(2.0 * x * Double.pi)) * 2.0 / 3.0
        ret += (20.0 * sin(x * Double.pi) + 40.0 * sin(x / 3.0 * Double.pi)) * 2.0 / 3.0
        ret += (150.0 * sin(x / 12.0 * Double.pi) + 300.0 * sin(x / 30.0 * Double.pi)) * 2.0 / 3.0
        return ret
    }
}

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

// MARK: - Location Map Picker (MapKit + Coordinate Input)

/// The map the place is picked on. It is MapKit and not a web view: this app
/// runs a whole Android machine at the same time, and a web view (with the
/// process that draws it) is enough for the system to kill the app.
struct LocationMapView: UIViewRepresentable {
    /// Where the map looks, in WGS-84.
    @Binding var center: CLLocationCoordinate2D
    /// The map was tapped: the place, in WGS-84.
    let onPick: @MainActor (CLLocationCoordinate2D) -> Void

    private static let span = 1500.0

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.pointOfInterestFilter = .excludingAll
        map.showsCompass = false
        map.showsScale = false
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.setRegion(region(for: center), animated: false)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let wanted = region(for: center)
        let deltaLat = abs(map.region.center.latitude - wanted.center.latitude)
        let deltaLon = abs(map.region.center.longitude - wanted.center.longitude)
        if deltaLat > 0.0002 || deltaLon > 0.0002 {
            map.setRegion(wanted, animated: true)
        }
    }

    /// The map of the mainland gives GCJ-02 and what is kept is WGS-84: the
    /// two are changed into one another.
    private func region(for coordinate: CLLocationCoordinate2D) -> MKCoordinateRegion {
        let shown = CoordinateTransform.wgs84ToGcj02(
            latitude: coordinate.latitude, longitude: coordinate.longitude)
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: shown.latitude, longitude: shown.longitude),
            latitudinalMeters: Self.span, longitudinalMeters: Self.span)
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        let onPick: @MainActor (CLLocationCoordinate2D) -> Void

        init(onPick: @escaping @MainActor (CLLocationCoordinate2D) -> Void) {
            self.onPick = onPick
        }

        func mapView(_ mapView: MKMapView, didTapAt point: CLLocationCoordinate2D) {
            let wgs = CoordinateTransform.gcj02ToWgs84(latitude: point.latitude, longitude: point.longitude)
            let picked = CLLocationCoordinate2D(latitude: wgs.latitude, longitude: wgs.longitude)
            Task { @MainActor in
                onPick(picked)
            }
        }
    }
}

struct LocationPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = VirtualLocationStore.shared
    @State private var latText: String = ""
    @State private var lonText: String = ""
    @State private var bdLatText: String = ""
    @State private var bdLonText: String = ""
    @State private var center = CLLocationCoordinate2D(latitude: 39.9087, longitude: 116.3975)

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LocationMapView(center: $center) { picked in
                    self.latText = self.format(picked.latitude)
                    self.lonText = self.format(picked.longitude)
                    self.center = picked
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Form {
                    Section("WGS-84 — 实际使用的坐标") {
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
                    Section("百度坐标 (BD-09) — 换算成 WGS-84") {
                        HStack {
                            Text("纬度")
                            TextField("39.915000", text: $bdLatText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                        }
                        HStack {
                            Text("经度")
                            TextField("116.404000", text: $bdLonText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                        }
                        Button("换算成 WGS-84 并填入") { self.convertBaidu() }
                    }
                }
                .frame(height: 280)
            }
            .navigationTitle("虚拟定位选点")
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
            .onChange(of: latText) { _, _ in self.moveMapToText() }
            .onChange(of: lonText) { _, _ in self.moveMapToText() }
        }
    }

    private func format(_ value: Double) -> String {
        String(format: "%.6f", value)
    }

    private func fill() {
        latText = format(store.latitude)
        lonText = format(store.longitude)
        let bd = CoordinateTransform.wgs84ToBd09(latitude: store.latitude, longitude: store.longitude)
        bdLatText = format(bd.latitude)
        bdLonText = format(bd.longitude)
        center = CLLocationCoordinate2D(latitude: store.latitude, longitude: store.longitude)
    }

    /// The coordinate was written by hand: the map follows it.
    private func moveMapToText() {
        guard let lat = Double(latText), let lon = Double(lonText) else { return }
        center = CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    /// A coordinate copied from Baidu, changed into WGS-84 and filled in.
    private func convertBaidu() {
        guard let lat = Double(bdLatText), let lon = Double(bdLonText) else { return }
        let wgs = CoordinateTransform.bd09ToWgs84(latitude: lat, longitude: lon)
        latText = format(wgs.latitude)
        lonText = format(wgs.longitude)
        center = CLLocationCoordinate2D(latitude: wgs.latitude, longitude: wgs.longitude)
    }

    private func apply() {
        guard let lat = Double(latText), let lon = Double(lonText) else {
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
                    Text("设置模拟坐标（地图选点）")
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
            Text("开启虚拟定位后，Android 客户机（含微信）将直接接收纠偏后的模拟坐标；开启虚拟相机并选择图片后，拍照与取景将输出所选照片（新开启相机或重启应用时生效）。照片可按顺时针 90° 旋转，用来对上真实相机出图的方向。")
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

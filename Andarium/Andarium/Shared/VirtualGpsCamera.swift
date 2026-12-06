// SPDX-License-Identifier: GPL-2.0-or-later

import AndariumCore
import CoreLocation
import PhotosUI
import SwiftUI
import UIKit
import WebKit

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

    private static func wgs84ToGcj02(latitude: Double, longitude: Double) -> (latitude: Double, longitude: Double) {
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
        static let baiduAk = "virtualLocationBaiduAk"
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

    /// Optional Baidu Map JavaScript API AK (if empty, uses coordinate input + OpenStreetMap/fallback view).
    var baiduAk: String {
        didSet {
            UserDefaults.standard.set(baiduAk, forKey: Keys.baiduAk)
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
        self.baiduAk = defaults.string(forKey: Keys.baiduAk) ?? ""
    }

    func setBaiduCoordinate(latitude bdLat: Double, longitude bdLon: Double) {
        let wgs = CoordinateTransform.bd09ToWgs84(latitude: bdLat, longitude: bdLon)
        self.latitude = wgs.latitude
        self.longitude = wgs.longitude
        self.isEnabled = true
        onUpdate?()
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
    }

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
        guard let imagePath, FileManager.default.fileExists(atPath: imagePath) else { return nil }
        return UIImage(contentsOfFile: imagePath)
    }

    private init() {
        let defaults = UserDefaults.standard
        self.isEnabled = defaults.bool(forKey: Keys.enabled)
        let savedPath = defaults.string(forKey: Keys.imagePath)
        if let savedPath, FileManager.default.fileExists(atPath: savedPath) {
            self.imagePath = savedPath
        } else {
            self.imagePath = nil
        }
        syncRuntimeOverride()
    }

    func savePhotoData(_ data: Data) -> Bool {
        guard let image = UIImage(data: data) else { return false }
        let normalized = normalizeOrientation(image)
        guard let jpegData = normalized.jpegData(compressionQuality: 0.92) else { return false }
        let url = photoStorageURL()
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpegData.write(to: url, options: .atomic)
            self.imagePath = url.path
            self.isEnabled = true
            return true
        } catch {
            return false
        }
    }

    func clearPhoto() {
        if let imagePath {
            try? FileManager.default.removeItem(atPath: imagePath)
        }
        self.imagePath = nil
        self.isEnabled = false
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

    private func normalizeOrientation(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }
}

// MARK: - Baidu Map Picker (WKWebView + Coordinate Input)

struct BaiduMapWebView: UIViewRepresentable {
    let baiduAk: String
    let initialBdLat: Double
    let initialBdLon: Double
    let onSelectCoordinate: @MainActor (Double, Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelectCoordinate: onSelectCoordinate)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let userContentController = WKUserContentController()
        userContentController.add(context.coordinator, name: "coordPicked")
        config.userContentController = userContentController
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.scrollView.isScrollEnabled = false
        loadMap(in: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastAk != baiduAk {
            context.coordinator.lastAk = baiduAk
            loadMap(in: webView)
        }
    }

    private func loadMap(in webView: WKWebView) {
        let ak = baiduAk.trimmingCharacters(in: .whitespacesAndNewlines)
        let html: String
        if !ak.isEmpty {
            html = """
            <!DOCTYPE html>
            <html>
            <head>
              <meta charset="utf-8" />
              <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
              <style>html, body, #map { width: 100%; height: 100%; margin: 0; padding: 0; }</style>
              <script src="https://api.map.baidu.com/api?v=3.0&ak=\(ak)"></script>
            </head>
            <body>
              <div id="map"></div>
              <script>
                var map = new BMap.Map("map");
                var point = new BMap.Point(\(initialBdLon), \(initialBdLat));
                map.centerAndZoom(point, 15);
                map.enableScrollWheelZoom(true);
                var marker = new BMap.Marker(point);
                map.addOverlay(marker);
                map.addEventListener("click", function(e) {
                  map.clearOverlays();
                  var pt = new BMap.Point(e.point.lng, e.point.lat);
                  map.addOverlay(new BMap.Marker(pt));
                  window.webkit.messageHandlers.coordPicked.postMessage({ lat: e.point.lat, lng: e.point.lng });
                });
              </script>
            </body>
            </html>
            """
        } else {
            html = """
            <!DOCTYPE html>
            <html>
            <head>
              <meta charset="utf-8" />
              <meta name="viewport" content="width=device-width, initial-scale=1.0" />
              <style>
                body { font-family: -apple-system, sans-serif; display: flex; flex-direction: column;
                       align-items: center; justify-content: center; height: 100vh; margin: 0;
                       background: #f5f5f7; color: #333; padding: 20px; text-align: center; }
                .card { background: white; border-radius: 14px; padding: 18px; box-shadow: 0 2px 10px rgba(0,0,0,0.06); }
                h3 { margin: 0 0 8px 0; font-size: 16px; }
                p { margin: 0; font-size: 13px; color: #666; line-height: 1.5; }
              </style>
            </head>
            <body>
              <div class="card">
                <h3>百度地图选点</h3>
                <p>在下方填写你的百度地图 Web JS API AK 后即可加载交互式地图；<br/>也可以直接在下方输入百度坐标（BD-09）并点击确定。</p>
              </div>
            </body>
            </html>
            """
        }
        webView.loadHTMLString(html, baseURL: URL(string: "https://api.map.baidu.com"))
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var lastAk: String = ""
        let onSelectCoordinate: @MainActor (Double, Double) -> Void

        init(onSelectCoordinate: @escaping @MainActor (Double, Double) -> Void) {
            self.onSelectCoordinate = onSelectCoordinate
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "coordPicked",
                  let dict = message.body as? [String: Any],
                  let lat = dict["lat"] as? Double,
                  let lng = dict["lng"] as? Double
            else { return }
            Task { @MainActor in
                onSelectCoordinate(lat, lng)
            }
        }
    }
}

struct BaiduMapPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = VirtualLocationStore.shared
    @State private var bdLatText: String = ""
    @State private var bdLonText: String = ""
    @State private var akText: String = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                let initialBd = CoordinateTransform.wgs84ToBd09(latitude: store.latitude, longitude: store.longitude)
                BaiduMapWebView(
                    baiduAk: store.baiduAk,
                    initialBdLat: initialBd.latitude,
                    initialBdLon: initialBd.longitude
                ) { lat, lon in
                    bdLatText = String(format: "%.6f", lat)
                    bdLonText = String(format: "%.6f", lon)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Form {
                    Section("百度坐标 (BD-09) — 自动转为 WGS-84") {
                        HStack {
                            Text("纬度")
                            TextField("39.915", text: $bdLatText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                        }
                        HStack {
                            Text("经度")
                            TextField("116.404", text: $bdLonText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    Section("百度地图 AK（可选）") {
                        TextField("输入百度地图浏览器端 AK", text: $akText)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        Button("应用 AK 并刷新地图") {
                            store.baiduAk = akText.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                }
                .frame(height: 250)
            }
            .navigationTitle("虚拟定位选点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        if let lat = Double(bdLatText), let lon = Double(bdLonText) {
                            store.setBaiduCoordinate(latitude: lat, longitude: lon)
                        }
                        dismiss()
                    }
                }
            }
            .onAppear {
                let bd = CoordinateTransform.wgs84ToBd09(latitude: store.latitude, longitude: store.longitude)
                bdLatText = String(format: "%.6f", bd.latitude)
                bdLonText = String(format: "%.6f", bd.longitude)
                akText = store.baiduAk
            }
        }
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
                    Text("设置模拟坐标（百度地图）")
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
                Button("清除虚拟图片", role: .destructive) {
                    cameraStore.clearPhoto()
                    selectedPhotoItem = nil
                }
            }
        } header: {
            Text("虚拟定位与虚拟相机")
        } footer: {
            Text("开启虚拟定位后，Android 客户机（含微信）将直接接收纠偏后的模拟坐标；开启虚拟相机并选择图片后，拍照与取景将输出所选照片（新开启相机或重启应用时生效）。")
        }
        .sheet(isPresented: $showingMapPicker) {
            BaiduMapPickerSheet()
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

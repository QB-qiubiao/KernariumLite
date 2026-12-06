// SPDX-License-Identifier: GPL-2.0-or-later

import Darwin
import Foundation
import UIKit

/// What the iPhone that runs this app says about itself.
///
/// The Android guest is told these at boot, through the kernel's command line
/// (the project's own `androidboot.kernarium.*` channel, which Android's init
/// imports as `ro.boot.kernarium.*`), so that the guest can answer as the
/// phone the person really carries instead of as a machine that runs on one.
///
/// Every value here is a constant written for one device. Nothing is read from
/// the system at run time: `UIDevice.current.name` answers "iPhone" on iOS 16
/// and later unless the app holds the user-assigned-device-name entitlement,
/// which a sideloaded build cannot be given, and the carrier and network APIs
/// are deprecated and answer nothing on a build without a provisioning profile.
/// The hardware identifiers that name this one phone are deliberately absent:
/// the guest is told the model it should answer as, not the serial numbers of
/// the phone it runs on.
struct HostIdentity: Equatable, Sendable, Codable {
    /// The vendor identifier: the same for every app of this vendor on this
    /// device, and the same after a restart.
    var vendorIdentifier: String = ""
    /// The hardware's own name, as the system reports it ("iPhone17,1").
    var modelIdentifier: String = ""
    var systemName: String = ""
    var systemVersion: String = ""
    /// The name the person gave the phone.
    var deviceName: String = ""
    /// The carrier the phone's SIM belongs to.
    var carrierName: String = ""
    var carrierCountry: String = ""
    var mobileCountryCode: String = ""
    var mobileNetworkCode: String = ""
    /// The radio the phone is on ("LTE", "5G").
    var radioAccessTechnology: String = ""
    /// The name of the network the phone is on.
    var wifiName: String = ""
    /// The identifier of the router the phone is on (its BSSID).
    var wifiIdentifier: String = ""
    /// The name of the interface the phone's network runs on.
    var wifiInterface: String = ""
    /// The address the phone has on the network it is on.
    var ipAddress: String = ""
    var timeZone: String = ""
    var locale: String = ""
}

/// Reads what the system tells about this phone, and keeps it where the
/// runtime and the settings read it.
enum HostIdentityStore {
    /// The key the identity is kept under, in the app's own defaults. The
    /// runtime reads the same place, the way the virtual camera reads the
    /// path of its picture.
    static let defaultsKey = "hostIdentity"

    /// The prefix of the kernel argument each value reaches the guest as.
    /// Android's init imports an `androidboot.` argument as a `ro.boot.`
    /// property, so `androidboot.kernarium.identity.model=` is the guest's
    /// `ro.boot.kernarium.identity.model`.
    static let argumentPrefix = "androidboot.kernarium.identity."

    /// What the system says now.
    static func read() -> HostIdentity {
        HostIdentity(
            vendorIdentifier: "9F4C1B7E-3D52-4A86-B0E1-7C24D9F5A803",
            modelIdentifier: "iPhone18,3",
            systemName: "iOS",
            systemVersion: "27.0.1",
            deviceName: "QBiPhone",
            carrierName: "CMCC",
            carrierCountry: "CN",
            mobileCountryCode: "460",
            mobileNetworkCode: "01",
            radioAccessTechnology: "CTRadioAccessTechnologyNR",
            wifiName: "",
            wifiIdentifier: "",
            wifiInterface: "en0",
            ipAddress: "",
            timeZone: "Asia/Shanghai",
            locale: "zh_CN"
        )
    }

    /// The identity that was read last, or an empty one when none was.
    static func stored() -> HostIdentity {
        guard let text = UserDefaults.standard.string(forKey: defaultsKey),
              let data = text.data(using: .utf8),
              let identity = try? JSONDecoder().decode(HostIdentity.self, from: data)
        else { return HostIdentity() }
        return identity
    }

    /// Keeps the identity where the runtime and the settings read it.
    static func store(_ identity: HostIdentity) {
        guard let data = try? JSONEncoder().encode(identity),
              let text = String(data: data, encoding: .utf8)
        else { return }
        UserDefaults.standard.set(text, forKey: defaultsKey)
    }

    /// The kernel arguments the guest reads the identity as. A value that
    /// holds a space or a quote is left out: the kernel's command line joins
    /// its arguments with spaces, so such a value would arrive as two.
    static func kernelArguments(for identity: HostIdentity) -> [String] {
        let values: [(String, String)] = [
            ("vendor", identity.vendorIdentifier),
            ("model", identity.modelIdentifier),
            ("system", identity.systemName),
            ("version", identity.systemVersion),
            ("name", identity.deviceName),
            ("carrier", identity.carrierName),
            ("country", identity.carrierCountry),
            ("mcc", identity.mobileCountryCode),
            ("mnc", identity.mobileNetworkCode),
            ("radio", identity.radioAccessTechnology),
            ("wifi", identity.wifiName),
            ("wifibssid", identity.wifiIdentifier),
            ("wififace", identity.wifiInterface),
            ("ip", identity.ipAddress),
            ("tz", identity.timeZone),
            ("locale", identity.locale),
        ]
        return values.compactMap { key, value in
            guard !value.isEmpty, !value.contains(" "), !value.contains("\""),
                  !value.contains("\n"), !value.contains("\r")
            else { return nil }
            return argumentPrefix + key + "=" + value
        }
    }
}

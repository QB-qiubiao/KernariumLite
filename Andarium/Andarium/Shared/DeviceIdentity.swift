// SPDX-License-Identifier: GPL-2.0-or-later

import CoreTelephony
import Darwin
import Foundation
import UIKit

/// What the iPhone that runs this app says about itself.
///
/// The Android guest is told these at boot, through the kernel's command line
/// (the project's own `androidboot.kernarium.*` channel, which Android's init
/// imports as `ro.boot.kernarium.*`), so that the guest can answer as the
/// phone the person really carries instead of as a machine that runs on one.
/// Every value is read from the system; none of it names the person, and
/// none of it is written to a file of our own.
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
    ///
    /// iOS gives the name of a joined Wi-Fi network only to an app that holds
    /// the Access WiFi Information capability, and this app holds none: a
    /// sideloaded build cannot be given one. The name is therefore the one
    /// the person wrote in the settings, and empty until then.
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
        var identity = HostIdentity()
        identity.vendorIdentifier = UIDevice.current.identifierForVendor?.uuidString ?? ""
        identity.modelIdentifier = hardwareModel()
        identity.systemName = UIDevice.current.systemName
        identity.systemVersion = UIDevice.current.systemVersion
        identity.deviceName = UIDevice.current.deviceName
        identity.timeZone = TimeZone.current.identifier
        identity.locale = Locale.current.identifier
        readCarrier(into: &identity)
        readNetwork(into: &identity)
        return identity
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

    /// The hardware's own name, as the system reports it ("iPhone17,1"). The
    /// simulator and the Mac report their own instead.
    private static func hardwareModel() -> String {
        var name = utsname()
        guard uname(&name) == 0 else { return "" }
        return withUnsafeBytes(of: &name.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    /// The carrier the phone's SIM belongs to, and the radio it is on.
    ///
    /// The class is deprecated since iOS 16 and there is no public
    /// replacement for the carrier's name; it still answers, and a
    /// deprecation is a warning the build does not turn into an error.
    private static func readCarrier(into identity: inout HostIdentity) {
        let network = CTTelephonyNetworkInfo()
        if let provider = network.serviceSubscriberCellularProviders?.values.first {
            let carrier = provider.value
            identity.carrierName = carrier.carrierName ?? ""
            identity.carrierCountry = carrier.isoCountryCode ?? ""
            identity.mobileCountryCode = carrier.mobileCountryCode ?? ""
            identity.mobileNetworkCode = carrier.mobileNetworkCode ?? ""
        }
        if let radio = network.serviceCurrentRadioAccessTechnology?.values.first {
            identity.radioAccessTechnology = radio
        }
    }

    /// The interface the phone's network runs on, and the address it has on
    /// it.
    private static func readNetwork(into identity: inout HostIdentity) {
        var address: String = ""
        var interface: String = ""
        if let enumeration = getifaddrs() {
            var pointer: UnsafeMutablePointer<ifaddrs>? = enumeration
            while let current = pointer {
                let flags = Int32(current.pointee.ifa_flags)
                let up = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
                let name = String(cString: current.pointee.ifa_name)
                if up, name == "en0" || name == "pdp_ip0" {
                    interface = name
                    if let sa = current.pointee.ifa_addr {
                        var host = sa.pointee
                        if host.sa_family == UInt8(AF_INET) {
                            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                            if getnameinfo(&host, socklen_t(host.sa_len), &text, socklen_t(text.count),
                                           nil, 0, NI_NUMERICHOST) == 0 {
                                address = String(cString: text)
                            }
                        }
                    }
                }
                pointer = current.pointee.ifa_next
            }
            freeifaddrs(enumeration)
        }
        identity.ipAddress = address
        identity.wifiInterface = interface
    }
}

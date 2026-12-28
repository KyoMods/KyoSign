// swift-tools-version: 6.2
import PackageDescription

let openssl = "\(Context.packageDirectory)/Vendor/openssl"
let idevice = "\(Context.packageDirectory)/Vendor/idevice"
let appleAuth = "\(Context.packageDirectory)/Vendor/apple-auth"
let headers = ["zsign", "zsign/common"]

let package = Package(
    name: "Blitz",
    platforms: [.iOS("26.0")],
    products: [.library(name: "Blitz", targets: ["Blitz"])],
    targets: [
        .target(name: "Blitz", dependencies: ["CZsign", "CIdevice", "CAppleAuth"]),
        // zsign (MIT) plus a statically built OpenSSL, for signing on the phone.
        .target(
            name: "CZsign",
            // zlib comes from the system, which is tuned for Apple chips.
            exclude: ["zsign/LICENSE"],
            cSettings: headers.map { .headerSearchPath($0) } + [.unsafeFlags(["-mcpu=apple-a12"])],
            cxxSettings: headers.map { .headerSearchPath($0) } + [.unsafeFlags(["-I\(openssl)/include", "-mcpu=apple-a12"])],
            linkerSettings: [.unsafeFlags(["-L\(openssl)/lib"]), .linkedLibrary("crypto"), .linkedLibrary("z"), .linkedLibrary("compression")]
        ),
        // jkcoxson/idevice FFI (MIT) for on-device RemotePairing + AFC/installation_proxy over LocalDevVPN.
        .target(
            name: "CIdevice",
            cSettings: [.unsafeFlags(["-I\(idevice)/include", "-mcpu=apple-a12"])],
            linkerSettings: [
                .unsafeFlags(["-L\(idevice)/lib"]),
                .linkedLibrary("idevice_ffi"),
                .linkedLibrary("resolv"),
                .linkedFramework("Security"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        // apple-auth/apple-auth v0.1.6 (MIT) for local on-device ADI/Anisette + GrandSlam auth.
        .target(
            name: "CAppleAuth",
            cSettings: [.unsafeFlags(["-mcpu=apple-a12"])],
            linkerSettings: [
                .unsafeFlags(["-L\(appleAuth)/lib"]),
                .linkedLibrary("apple_auth"),
                .linkedLibrary("c++"),
                .linkedLibrary("z"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5],
    cxxLanguageStandard: .cxx17
)

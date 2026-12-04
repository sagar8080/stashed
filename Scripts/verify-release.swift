#!/usr/bin/env swift
import Foundation
import Security

// Usage: xcrun swift Scripts/verify-release.swift /path/to/Stashed.app
// Verifies the signed artifact without launching it or modifying the bundle or Keychain.
struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func check(_ status: OSStatus, _ action: String) throws {
    guard status == errSecSuccess else {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "Security.framework error"
        throw Failure("\(action): \(message) (\(status))")
    }
}

func staticCode(for location: URL, arch: String? = nil) throws -> SecStaticCode {
    let attributes = arch.map { [kSecCodeAttributeArchitecture as String: $0] } ?? [:]
    var code: SecStaticCode?
    try check(SecStaticCodeCreateWithPathAndAttributes(location as CFURL, [], attributes as CFDictionary, &code),
              "Open signed component")
    guard let code else { throw Failure("Missing static code object") }
    return code
}

struct Component {
    let path: String
    let id: String
    let entitlements: Set<String>
    var architectures = ["arm64", "x86_64"]
}

let sandbox = "com.apple.security.app-sandbox"
let components = [
    Component(path: "", id: "com.stashed.personal",
              entitlements: [sandbox, "com.apple.security.network.client", "com.apple.security.files.user-selected.read-write"]),
    Component(path: "Contents/Frameworks/SQLCipher.framework", id: "net.zetetic.SQLCipher", entitlements: []),
    Component(path: "Contents/PlugIns/SafariWebExtension.appex", id: "com.stashed.personal.SafariWebExtension", entitlements: [sandbox]),
    // The model helper's sandbox has nothing else: no network, no user files, no app groups.
    // MLX needs Apple silicon, as macOS 27 does, so it has no Intel slice.
    Component(path: "Contents/XPCServices/StashedModelHelper.xpc", id: "com.stashed.personal.ModelHelper",
              entitlements: [sandbox], architectures: ["arm64"]),
]

struct Signer: Equatable {
    let team: String
    let certificate: Data
}

func inspect(_ code: SecStaticCode, expected: Component) throws -> Signer {
    var info: CFDictionary?
    try check(SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info), "Read signature")
    guard let info = info as NSDictionary?, info[kSecCodeInfoIdentifier] as? String == expected.id else {
        throw Failure("Unexpected signing identifier")
    }
    guard let flags = info[kSecCodeInfoFlags] as? NSNumber,
          flags.uint32Value & SecCodeSignatureFlags.runtime.rawValue != 0,
          flags.uint32Value & SecCodeSignatureFlags.adhoc.rawValue == 0 else {
        throw Failure("Requires a certificate signature with Hardened Runtime")
    }
    // The decoded dictionary also covers DER entitlements embedded by modern Xcode.
    let entitlements: [String: Any]
    if let decoded = info[kSecCodeInfoEntitlementsDict] as? [String: Any] { entitlements = decoded }
    else if info[kSecCodeInfoEntitlements] == nil { entitlements = [:] }
    else { throw Failure("Could not decode the signed entitlements") }
    let extra = Set(entitlements.keys).subtracting(expected.entitlements)
    guard extra.isEmpty else { throw Failure("Unexpected signed entitlement(s): " + extra.sorted().joined(separator: ", ")) }
    for key in expected.entitlements.sorted() {
        guard let value = entitlements[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID(), value.boolValue else {
            throw Failure("Missing required Boolean entitlement \(key)")
        }
    }
    guard let team = info[kSecCodeInfoTeamIdentifier] as? String, !team.isEmpty,
          let certificates = info[kSecCodeInfoCertificates] as? [SecCertificate], let leaf = certificates.first else {
        throw Failure("Missing signing team or certificate")
    }
    return Signer(team: team, certificate: SecCertificateCopyData(leaf) as Data)
}

func verify(_ app: URL) throws {
    var appleSigner: SecRequirement?
    try check(SecRequirementCreateWithString("anchor apple generic" as CFString, [], &appleSigner), "Create signing requirement")
    let root = try staticCode(for: app)
    let options = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
    try check(SecStaticCodeCheckValidity(root, options, appleSigner), "Verify all slices and nested signatures")

    var problems: [String] = []
    var signer: Signer?
    for component in components {
        let location = component.path.isEmpty ? app : app.appendingPathComponent(component.path)
        let slices = Bundle(url: location)?.executableArchitectures?.map(\.int32Value) ?? []
        let expected = component.architectures.map { $0 == "arm64" ? CPU_TYPE_ARM64 : CPU_TYPE_X86_64 }
        guard Set(slices) == Set(expected), slices.count == expected.count else {
            problems.append("\(component.id): expected exactly \(component.architectures.joined(separator: " and "))")
            continue
        }
        for arch in component.architectures {
            do {
                let code = try staticCode(for: location, arch: arch)
                let actual = try inspect(code, expected: component)
                if let signer, signer != actual { throw Failure("Signing team or leaf certificate differs between components or slices") }
                signer = actual
            } catch { problems.append("\(component.id) [\(arch)]: \(error)") }
        }
    }
    guard problems.isEmpty, let signer else { throw Failure(problems.joined(separator: "\n")) }
    print("Verified Stashed, SQLCipher, SafariWebExtension and the model helper (team \(signer.team)).")
}

do {
    guard CommandLine.arguments.count == 2 else { throw Failure("Usage: verify-release.swift /path/to/Stashed.app") }
    try verify(URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL.resolvingSymlinksInPath())
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}

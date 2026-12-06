// Spike: does Apple's URLSession/Security accept the server's hand-built certificate when we pin its fingerprint?
// Usage: swiftc -O swift-pin-check.swift -o swift-pin-check && ./swift-pin-check 127.0.0.1:PORT
// It makes three calls: learn the fingerprint, call again with the right pin (must work), call with a wrong pin (must fail).
import Foundation
import CryptoKit
import Security

final class Pinner: NSObject, URLSessionDelegate {
    var expected: String?
    var observed = ""
    var certificateParsed = false

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        certificateParsed = true  // Security created a SecCertificate from the server's DER
        let der = SecCertificateCopyData(leaf) as Data
        observed = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        if let expected, expected != observed {
            completionHandler(.cancelAuthenticationChallenge, nil)
        } else {
            completionHandler(.useCredential, URLCredential(trust: trust))
        }
    }
}

func fetch(_ address: String, pin: String?) -> (status: Int?, fingerprint: String, parsed: Bool, error: String?) {
    let pinner = Pinner()
    pinner.expected = pin
    let configuration = URLSessionConfiguration.ephemeral
    configuration.tlsMinimumSupportedProtocolVersion = .TLSv13
    let session = URLSession(configuration: configuration, delegate: pinner, delegateQueue: nil)
    let semaphore = DispatchSemaphore(value: 0)
    var status: Int?
    var failure: String?
    session.dataTask(with: URL(string: "https://\(address)/v1/hello")!) { _, response, error in
        status = (response as? HTTPURLResponse)?.statusCode
        failure = error?.localizedDescription
        semaphore.signal()
    }.resume()
    _ = semaphore.wait(timeout: .now() + 20)
    return (status, pinner.observed, pinner.certificateParsed, failure)
}

guard CommandLine.arguments.count == 2 else { print("usage: swift-pin-check host:port"); exit(2) }
let address = CommandLine.arguments[1]
var failed = false
func check(_ ok: Bool, _ message: String) { print((ok ? "PASS " : "FAIL ") + message); if !ok { failed = true } }

let first = fetch(address, pin: nil)
check(first.parsed && first.fingerprint.count == 64, "Security parsed the server certificate and produced a fingerprint")
check(first.status == 200, "first contact (no pin yet) reached /v1/hello over TLS 1.3 (status \(first.status ?? -1), \(first.error ?? "no error"))")
let pinned = fetch(address, pin: first.fingerprint)
check(pinned.status == 200, "pinned to the observed fingerprint: accepted (status \(pinned.status ?? -1))")
let wrong = fetch(address, pin: String(repeating: "0", count: 64))
check(wrong.status == nil && wrong.error != nil, "pinned to a wrong fingerprint: refused")
exit(failed ? 1 : 0)

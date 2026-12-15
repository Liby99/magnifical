import Foundation
import Network
import Security

/// Authenticated mail submission over implicit TLS (RFC 8314). No calendar API,
/// embedded relay, web account or unencrypted fallback is involved.
public struct InvitationMailAccount: Equatable, Codable, Sendable {
    public var address = ""
    public var host = ""
    public var port = "465"
    public var username = ""
    public var password = ""

    public init() {}

    var usable: Bool {
        InvitationFormat.mailbox(address) && InvitationFormat.mailbox("mail@" + host)
            && UInt16(port).map { $0 > 0 } == true
            && !username.isEmpty && !password.isEmpty
            && !username.contains("\0") && !password.contains("\0")
    }

    public func send(_ message: InvitationMessage) async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["CC_DEMO"] == nil, env["CC_DEMO_DATADIR"] == nil, env["XCTestConfigurationFilePath"] == nil else {
            throw InvitationError.disabled
        }
        guard usable, message.sender == address, let number = UInt16(port),
              let endpoint = NWEndpoint.Port(rawValue: number) else { throw InvitationError.invalidSettings }
        let channel = TLSMailChannel(host: host, port: endpoint)
        defer { channel.close() }
        try await withTaskCancellationHandler {
            var smtp = InvitationSMTP(channel: channel)
            try await smtp.submit(message, account: self)
        } onCancel: {
            channel.close()
        }
    }
}

/// The session is written against a byte stream so tests control fragmentation,
/// server replies and acknowledgement failures without an actual mail server.
protocol MailChannel: Sendable {
    func write(_ data: Data) async throws
    func read() async throws -> Data
}

private final class TLSMailChannel: MailChannel, @unchecked Sendable {
    let connection: NWConnection
    let timeout: DispatchWorkItem

    init(host: String, port: NWEndpoint.Port) {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, host)
        // Network.framework performs the normal certificate and host checks.
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        let link = NWConnection(host: .init(host), port: port, using: parameters)
        connection = link
        let queue = DispatchQueue(label: "dev.magnifical.invitation-mail", qos: .userInitiated)
        timeout = DispatchWorkItem { [weak link] in link?.cancel() }
        queue.asyncAfter(deadline: .now() + 60, execute: timeout)
        link.start(queue: queue)
    }

    func close() {
        timeout.cancel()
        connection.cancel()
    }

    func write(_ data: Data) async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if error != nil {
                    continuation.resume(throwing: InvitationError.connection)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    func read() async throws -> Data {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                guard let data, !data.isEmpty else {
                    continuation.resume(throwing: InvitationError.connection)
                    return
                }
                continuation.resume(returning: data)
            }
        }
    }
}

struct InvitationSMTP {
    let channel: any MailChannel
    private var buffer = Data()
    init(channel: any MailChannel) {
        self.channel = channel
    }

    mutating func submit(_ message: InvitationMessage, account: InvitationMailAccount) async throws {
        guard account.usable, message.sender == account.address else { throw InvitationError.invalidSettings }
        try await expect([220])
        try await write("EHLO [127.0.0.1]")
        let greeting = try await reply()
        guard greeting.code == 250 else { throw InvitationError.connection }
        let auth = greeting.lines.map { $0.uppercased().replacingOccurrences(of: "AUTH=", with: "AUTH ") }
            .filter { $0.hasPrefix("AUTH ") }.flatMap { $0.split(separator: " ") }
        if auth.contains("PLAIN") {
            try await write("AUTH PLAIN")
            try await expect([334], failure: .login)
            let bytes = Data(("\0" + account.username + "\0" + account.password).utf8)
            try await write(bytes.base64EncodedString())
        } else if auth.contains("LOGIN") {
            try await write("AUTH LOGIN")
            try await expect([334], failure: .login)
            try await write(Data(account.username.utf8).base64EncodedString())
            try await expect([334], failure: .login)
            try await write(Data(account.password.utf8).base64EncodedString())
        } else {
            throw InvitationError.unsupportedAuth
        }
        try await expect([235], failure: .login)
        try await write("MAIL FROM:<" + message.sender + ">")
        try await expect([250])
        // Stop before DATA if even one address is refused. There is no partial
        // send to the other guests and no blind automatic retry.
        for address in message.recipients {
            try await write("RCPT TO:<" + address + ">")
            try await expect([250, 251, 252])
        }
        try await write("DATA")
        try await expect([354])
        let response: (code: Int, lines: [String])
        do {
            try await channel.write(Self.dataBlock(message.email))
            response = try await reply()
        } catch {
            throw InvitationError.uncertain
        }
        guard response.code == 250 else { throw InvitationError.declined }
        try? await write("QUIT")
    }

    static func dataBlock(_ message: String) -> Data {
        var bytes = message.replacingOccurrences(of: "\r\n.", with: "\r\n..")
        if bytes.hasPrefix(".") {
            bytes = "." + bytes
        }
        if !bytes.hasSuffix("\r\n") {
            bytes += "\r\n"
        }
        return Data((bytes + ".\r\n").utf8)
    }

    private func write(_ line: String) async throws {
        try await channel.write(Data((line + "\r\n").utf8))
    }

    private mutating func expect(_ codes: Set<Int>, failure: InvitationError = .declined) async throws {
        let response = try await reply()
        guard codes.contains(response.code) else { throw failure }
    }

    private mutating func reply() async throws -> (code: Int, lines: [String]) {
        var status: Int?
        var lines = [String]()
        let delimiter = Data([13, 10])
        while lines.count < 100 {
            while buffer.range(of: delimiter) == nil {
                let bytes = try await channel.read()
                guard !bytes.isEmpty, buffer.count + bytes.count <= 32768 else { throw InvitationError.connection }
                buffer.append(bytes)
            }
            guard let end = buffer.range(of: delimiter) else { throw InvitationError.connection }
            let line = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex ..< end.upperBound)
            guard line.count >= 3, let code = Int(line.prefix(3)), code == (status ?? code)
            else { throw InvitationError.connection }
            status = code
            let separator = line.dropFirst(3).first
            lines.append(String(line.dropFirst(4)))
            if separator == " " || separator == nil {
                return (code, lines)
            }
            guard separator == "-" else { throw InvitationError.connection }
        }
        throw InvitationError.connection
    }
}

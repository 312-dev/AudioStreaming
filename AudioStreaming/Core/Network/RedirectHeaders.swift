//
//  RedirectHeaders.swift
//  AudioStreaming
//

import Foundation

/// What a redirected request takes with it. Headers added for a server, such as an access token, are
/// meant for that server alone, and URLSession carries every one of them to wherever a redirect points.
enum RedirectHeaders {
    /// Headers about the transfer itself, which any server can be sent.
    static let transferHeaders: Set<String> = [
        "accept", "accept-encoding", "accept-language", "range", "if-range",
        "if-modified-since", "if-none-match", "icy-metadata",
    ]

    /// Whether `next` is the same server as `previous`: the same scheme, host and port, or the same host
    /// moving from http to https on the usual port or the same one. Moving down to http is not.
    static func isSameServer(_ previous: URL, _ next: URL) -> Bool {
        guard let fromScheme = previous.scheme?.lowercased(), let toScheme = next.scheme?.lowercased(),
              let fromHost = previous.host?.lowercased(), fromHost == next.host?.lowercased()
        else { return false }
        let fromPort = previous.port ?? defaultPort(fromScheme)
        let toPort = next.port ?? defaultPort(toScheme)
        if fromScheme == toScheme { return fromPort == toPort }
        guard fromScheme == "http", toScheme == "https" else { return false }
        return toPort == 443 || toPort == fromPort
    }

    /// The request to follow `redirect` with, after `previous` was answered with it.
    ///
    /// To the same server it carries every header of `previous`, Authorization included, which URLSession
    /// leaves out. To another it carries only the transfer headers.
    static func request(for redirect: URLRequest, after previous: URLRequest) -> URLRequest {
        guard let from = previous.url, let to = redirect.url else { return redirect }
        var next = redirect
        let isSame = isSameServer(from, to)
        // Assigning `allHTTPHeaderFields` adds to the fields already there and removes none, so each one
        // that goes is cleared by name.
        for name in (redirect.allHTTPHeaderFields ?? [:]).keys where !isSame && !transferHeaders.contains(name.lowercased()) {
            next.setValue(nil, forHTTPHeaderField: name)
        }
        if isSame {
            for (name, value) in previous.allHTTPHeaderFields ?? [:] where next.value(forHTTPHeaderField: name) == nil {
                next.setValue(value, forHTTPHeaderField: name)
            }
        }
        return next
    }

    private static func defaultPort(_ scheme: String) -> Int? {
        switch scheme {
        case "http": return 80
        case "https": return 443
        default: return nil
        }
    }
}

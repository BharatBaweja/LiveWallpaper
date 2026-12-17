import AppKit

/// Ready-made custom widgets to start from, and the "build it with AI" prompt.
enum WidgetTemplates {
    struct Example {
        var title: String
        var name: String
        var symbol: String
        var interval: Int
        var command: String
    }

    static let examples: [Example] = [
        Example(title: "Public API: weather (no key needed)", name: "Weather", symbol: "cloud", interval: 900, command: #"""
        # Open-Meteo is free and needs no key. Change latitude/longitude for your city.
        curl -fsS --max-time 15 "https://api.open-meteo.com/v1/forecast?latitude=51.51&longitude=-0.13&current=temperature_2m,apparent_temperature,wind_speed_10m" |
        jq '{title: "London", value: (.current.temperature_2m | round), unit: "°C",
             subtitle: "Feels like \(.current.apparent_temperature | round)° · wind \(.current.wind_speed_10m) km/h"}'
        """#),
        Example(title: "Public API: GitHub repository", name: "GitHub", symbol: "star", interval: 1800, command: #"""
        curl -fsSL --max-time 15 https://api.github.com/repos/swiftlang/swift |
        jq '{title: .full_name, value: .stargazers_count, unit: "stars",
             subtitle: "\(.open_issues_count) open issues · \(.forks_count) forks", link: .html_url}'
        """#),
        Example(title: "Internal API with a token from the Keychain", name: "My Tickets", symbol: "ticket", interval: 300, command: #"""
        # Store the token once, in Terminal:  security add-generic-password -s my-api -a "$USER" -w
        TOKEN=$(security find-generic-password -s my-api -w)
        curl -fsS --max-time 20 -H "Authorization: Bearer $TOKEN" \
          "https://internal.example.com/api/tickets?assignee=me" |
        jq '{title: "My tickets", value: (.items | length), unit: "open",
             items: [.items[:6][] | {label: .title, value: .priority,
                     status: (if .priority == "P1" then "error" elif .priority == "P2" then "warn" else "ok" end)}],
             link: "https://internal.example.com/tickets"}'
        """#),
        Example(title: "Service health checks", name: "Service Health", symbol: "server.rack", interval: 300, command: #"""
        # One line per service: name and URL. 2xx/3xx = ok, other codes = warn, no answer = error.
        items=()
        for name url in \
            Website https://www.apple.com \
            GitHub  https://github.com \
            Example https://example.com/does-not-exist; do
          code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 "$url")
          case $code in 2*|3*) s=ok;; 000) s=error; code=down;; *) s=warn;; esac
          items+=("{\"label\": \"$name\", \"value\": \"$code\", \"status\": \"$s\"}")
        done
        echo "{\"title\": \"Service health\", \"items\": [${(j:, :)items}]}"
        """#),
        Example(title: "JSON file on this Mac", name: "Sales Today", symbol: "dollarsign.circle", interval: 300, command: #"""
        # Reads a JSON file another tool keeps up to date, e.g. {"total": 8420, "target": 10000, "orders": 37}
        jq '{title: "Sales today", value: .total, unit: "USD", subtitle: "\(.orders) orders · target \(.target)",
             progress: (.total / .target), status: (if .total >= .target then "ok" else "warn" end)}' \
          ~/.config/live-wallpaper/sales.json
        """#),
        Example(title: "Static JSON: every field", name: "Demo", symbol: "chart.bar", interval: 3600, command: #"""
        cat <<'EOF'
        {"title": "Release 4.2", "value": 86, "unit": "%", "subtitle": "12 of 14 checks passed",
         "status": "warn", "progress": 0.86,
         "items": [{"label": "Build", "value": "passed", "status": "ok"},
                   {"label": "UI tests", "value": "2 failing", "status": "error"},
                   {"label": "Review", "value": "approved", "status": "ok"}],
         "link": "https://example.com/releases/4.2"}
        EOF
        """#),
        Example(title: "Plain text from commands", name: "Today", symbol: "calendar", interval: 900, command: #"""
        date '+%A %d %B'
        uptime | sed 's/.*up/up/'
        """#),
    ]

    // MARK: AI prompt

    /// A prompt to paste into any AI assistant. The user answers the questions at the end, and the
    /// assistant replies with a widget definition; pasting that reply into the command box fills in the widget.
    static var aiPrompt: String {
        let macOS = ProcessInfo.processInfo.operatingSystemVersion
        let jq = FileManager.default.isExecutableFile(atPath: "/usr/bin/jq") ? "jq is available at /usr/bin/jq." : "jq is NOT installed; use osascript -l JavaScript or plain zsh to build JSON."
        return """
        Please create a custom desktop widget for me for the macOS app "Live Wallpaper".

        HOW THE APP RUNS A WIDGET
        - It runs one shell command on a schedule and shows what the command prints.
        - The command runs as: zsh -l -c "<command>", from my home folder, as my user, on macOS \(macOS.majorVersion).\(macOS.minorVersion). It is stopped after 30 seconds. There is no terminal and no input.
        - curl is available. \(jq) Don't rely on python3 or Homebrew tools unless I say I have them.
        - Never put passwords or tokens in the command. Read them from the macOS Keychain with: security find-generic-password -s <service> -w. Tell me the one-time command to store it (security add-generic-password -s <service> -a "$USER" -w).
        - Avoid reading ~/Desktop, ~/Documents or ~/Downloads (macOS asks for permission).
        - Use curl -fsS --max-time 20 so failures show as errors in the widget.

        WHAT THE COMMAND MUST PRINT
        Either plain text, or ONE JSON object. Every field is optional:
        {
          "title": "string, replaces the widget name",
          "value": "string or number, shown big",
          "unit": "string next to the value",
          "subtitle": "string under the value",
          "status": "ok | warn | error (green / orange / red)",
          "progress": "number from 0 to 1, shown as a bar",
          "items": [{"label": "string", "value": "string or number", "status": "ok | warn | error"}],
          "text": "extra lines, shown in a monospaced font",
          "link": "https://... opened when I click the widget",
          "app": "an app to open on click instead of a link, by name (Activity Monitor) or bundle id"
        }
        Up to 20 items are shown. Keep it glanceable.

        HOW TO REPLY
        1. If anything is unclear, ask me before writing the widget.
        2. Then give any one-time setup steps (for example storing a token), briefly.
        3. Then give the widget as ONE JSON object in a single ```json code block, exactly in this shape:
        {"liveWallpaperWidget": 1, "name": "Short name", "symbol": "an SF Symbols name, e.g. chart.bar", "command": "the full zsh command", "interval": 300, "size": "medium"}
        interval is in seconds: 30, 60, 300, 900, 1800 or 3600. size is small, medium or large.
        I will copy your whole reply and paste it into the app.

        MY ANSWERS
        1. What should the widget show?
        2. Where does the data come from? (API URL, a command, or a file.) If it's an API, paste an example response here:
        3. How does it authenticate? (none, bearer token, API key header, VPN only, other)
        4. Which numbers or fields matter, and when is it good, a warning, or bad?
        5. How often should it refresh?
        6. Anything else: name, size, a link or app to open when I click it?
        """
    }

    /// Reads a widget definition out of an AI reply (with or without code fences and other text).
    static func widget(fromAIReply text: String) -> CustomWidget? {
        guard let obj = firstJSONObject(in: text, containing: "liveWallpaperWidget")
                ?? firstJSONObject(in: text, containing: "command"),
              let command = obj["command"] as? String, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        var w = CustomWidget()
        w.command = command
        if let name = obj["name"] as? String, !name.isEmpty { w.name = name }
        if let symbol = obj["symbol"] as? String, NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil {
            w.symbol = symbol
        }
        if let seconds = (obj["interval"] as? NSNumber)?.intValue {
            w.interval = CustomWidget.intervals.map(\.0).min { abs($0 - seconds) < abs($1 - seconds) } ?? 300
        }
        if let size = (obj["size"] as? String).flatMap({ CustomWidget.Size(rawValue: $0.lowercased()) }) { w.size = size }
        return w
    }

    /// Finds the first balanced {...} in the text that parses as JSON and has the given key.
    private static func firstJSONObject(in text: String, containing key: String) -> [String: Any]? {
        let chars = Array(text.unicodeScalars)
        var start = 0
        while start < chars.count {
            guard let open = chars[start...].firstIndex(of: "{") else { return nil }
            var depth = 0, inString = false, escaped = false
            var i = open
            while i < chars.count {
                let c = chars[i]
                if inString {
                    if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
                } else if c == "\"" { inString = true }
                else if c == "{" { depth += 1 }
                else if c == "}" {
                    depth -= 1
                    if depth == 0 {
                        var s = String.UnicodeScalarView(); s.append(contentsOf: chars[open...i])
                        if let data = String(s).data(using: .utf8),
                           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], obj[key] != nil {
                            return obj
                        }
                        break
                    }
                }
                i += 1
            }
            start = open + 1
        }
        return nil
    }
}

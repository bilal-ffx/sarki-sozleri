// Şarkı Sözleri — Spotify'da çalan şarkının sözlerini ekranın köşesinde,
// her pencerenin üstünde, kayan ve kelime kelime vurgulanan şekilde gösterir.
// Sözler: LRCLIB (https://lrclib.net) — ücretsiz, API anahtarı gerekmez.

import AppKit
import SwiftUI
import Combine
import Carbon
import ServiceManagement

// MARK: - Kayıt (~/Library/Logs/SarkiSozleri.log)

@MainActor private var lastLogLine = ""

@MainActor func dlog(_ s: String) {
    if s == lastLogLine { return }
    lastLogLine = s
    let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/SarkiSozleri.log")
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    let line = "[\(f.string(from: Date()))] \(s)\n"
    guard let data = line.data(using: .utf8) else { return }
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile()
        h.write(data)
        try? h.close()
    } else {
        try? data.write(to: url)
    }
}

// MARK: - Modeller

struct LyricWord {
    let text: String
    let start: Double
}

struct LyricLine {
    let time: Double
    let text: String
    var words: [LyricWord]
    var timedWords: Bool   // true: kelime zamanları LRC'den geldi, false: tahmin
}

struct TrackInfo: Equatable {
    let id: String
    let name: String
    let artist: String
    let album: String
    let duration: Double // saniye
    var key: String { "\(id)|\(name)|\(artist)" }
}

enum LyricsPayload {
    case synced([LyricLine])
    case plain([String])
    case instrumental
    case notFound
    case networkError
}

enum Corner: Int, CaseIterable {
    case topRight = 0, topLeft, bottomRight, bottomLeft

    var title: String {
        switch self {
        case .topRight: return "Sağ Üst"
        case .topLeft: return "Sol Üst"
        case .bottomRight: return "Sağ Alt"
        case .bottomLeft: return "Sol Alt"
        }
    }

    var alignment: Alignment {
        switch self {
        case .topRight: return .topTrailing
        case .topLeft: return .topLeading
        case .bottomRight: return .bottomTrailing
        case .bottomLeft: return .bottomLeading
        }
    }

    var next: Corner { Corner(rawValue: (rawValue + 1) % 4) ?? .topRight }
}

// MARK: - LRCLIB

struct LrcLibResult: Decodable {
    let duration: Double?
    let instrumental: Bool?
    let plainLyrics: String?
    let syncedLyrics: String?
}

enum LrcLib {
    static func fetch(_ t: TrackInfo) async -> LyricsPayload {
        do {
            if let p = try await get(t) { return p }
            if let p = try await search(track: t.name, artist: t.artist, duration: t.duration) { return p }
            let cleaned = clean(t.name)
            if !cleaned.isEmpty, cleaned != t.name,
               let p = try await search(track: cleaned, artist: t.artist, duration: t.duration) {
                return p
            }
            return .notFound
        } catch {
            return .networkError
        }
    }

    private static func request(_ url: URL) async throws -> (Data, Int) {
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("SarkiSozleri/1.1 (macOS)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private static func makeURL(_ base: String, _ items: [URLQueryItem]) -> URL? {
        guard var c = URLComponents(string: base) else { return nil }
        c.queryItems = items
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url
    }

    private static func get(_ t: TrackInfo) async throws -> LyricsPayload? {
        guard t.duration > 0,
              let url = makeURL("https://lrclib.net/api/get", [
                URLQueryItem(name: "artist_name", value: t.artist),
                URLQueryItem(name: "track_name", value: t.name),
                URLQueryItem(name: "album_name", value: t.album),
                URLQueryItem(name: "duration", value: String(Int(t.duration.rounded())))
              ]) else { return nil }
        let (data, code) = try await request(url)
        guard code == 200,
              let r = try? JSONDecoder().decode(LrcLibResult.self, from: data) else { return nil }
        return payload(from: r)
    }

    private static func search(track: String, artist: String, duration: Double) async throws -> LyricsPayload? {
        guard let url = makeURL("https://lrclib.net/api/search", [
            URLQueryItem(name: "track_name", value: track),
            URLQueryItem(name: "artist_name", value: artist)
        ]) else { return nil }
        let (data, code) = try await request(url)
        guard code == 200 else { return nil }
        let results = (try? JSONDecoder().decode([LrcLibResult].self, from: data)) ?? []

        let close = results.filter { r in
            guard duration > 0, let d = r.duration else { return true }
            return abs(d - duration) <= 15
        }
        let sorted = close.sorted { a, b in
            let sa = !(a.syncedLyrics ?? "").isEmpty
            let sb = !(b.syncedLyrics ?? "").isEmpty
            if sa != sb { return sa }
            return abs((a.duration ?? duration) - duration) < abs((b.duration ?? duration) - duration)
        }
        for r in sorted {
            if let p = payload(from: r) { return p }
        }
        return nil
    }

    private static func payload(from r: LrcLibResult) -> LyricsPayload? {
        if r.instrumental == true { return .instrumental }
        if let s = r.syncedLyrics, !s.isEmpty {
            let lines = parseLRC(s)
            if !lines.isEmpty { return .synced(lines) }
        }
        if let p = r.plainLyrics, !p.isEmpty {
            let lines = p.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if !lines.isEmpty { return .plain(lines) }
        }
        return nil
    }

    private static func time(_ m: String, _ s: String) -> Double {
        (Double(m) ?? 0) * 60 + (Double(s.replacingOccurrences(of: ":", with: ".")) ?? 0)
    }

    /// [mm:ss.xx] satır zamanlarını ve varsa <mm:ss.xx> kelime zamanlarını okur.
    static func parseLRC(_ s: String) -> [LyricLine] {
        guard let lineRe = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]"#),
              let wordRe = try? NSRegularExpression(pattern: #"<(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)>([^<]*)"#)
        else { return [] }

        var out: [LyricLine] = []
        for raw in s.components(separatedBy: .newlines) {
            let ns = raw as NSString
            let full = NSRange(location: 0, length: ns.length)
            let stamps = lineRe.matches(in: raw, range: full)
            if stamps.isEmpty { continue }

            let body = lineRe.stringByReplacingMatches(in: raw, range: full, withTemplate: "")
            let bodyNS = body as NSString
            var words: [LyricWord] = []
            if stamps.count == 1 {
                for m in wordRe.matches(in: body, range: NSRange(location: 0, length: bodyNS.length)) {
                    let t = time(bodyNS.substring(with: m.range(at: 1)), bodyNS.substring(with: m.range(at: 2)))
                    let w = bodyNS.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces)
                    if !w.isEmpty { words.append(LyricWord(text: w, start: t)) }
                }
            }
            let text: String
            if !words.isEmpty {
                text = words.map { $0.text }.joined(separator: " ")
            } else {
                text = body.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
            }
            for m in stamps {
                let t = time(ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)))
                out.append(LyricLine(time: t, text: text.isEmpty ? "♪" : text,
                                     words: words, timedWords: !words.isEmpty))
            }
        }
        out.sort { $0.time < $1.time }
        return estimateWords(out)
    }

    /// Kelime zamanı olmayan satırlarda, satır süresini harf sayısına göre kelimelere dağıtır.
    static func estimateWords(_ lines: [LyricLine]) -> [LyricLine] {
        var result = lines
        for i in result.indices where result[i].words.isEmpty {
            let line = result[i]
            let parts = line.text.split(separator: " ").map(String.init)
            guard !parts.isEmpty, line.text != "♪" else { continue }
            let next = i + 1 < result.count ? result[i + 1].time : line.time + 6
            let chars = Double(line.text.count)
            let dur = max(0.3, min(next - line.time - 0.1, max(1.0, chars * 0.09)))
            let total = Double(parts.reduce(0) { $0 + $1.count + 1 })
            var acc = 0.0
            var words: [LyricWord] = []
            for p in parts {
                words.append(LyricWord(text: p, start: line.time + dur * acc / total))
                acc += Double(p.count + 1)
            }
            result[i].words = words
        }
        return result
    }

    static func clean(_ s: String) -> String {
        var r = s
        if let range = r.range(of: " - ") { r = String(r[..<range.lowerBound]) }
        r = r.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        return r.trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Spotify + söz durumu + ayarlar

@MainActor
final class LyricsController: NSObject, ObservableObject {
    @Published private(set) var track: TrackInfo?
    @Published private(set) var status: String?
    @Published private(set) var currentIndex = -1
    @Published private(set) var currentWordIndex = -1
    @Published private(set) var isPlaying = false
    @Published private(set) var permissionProblem = false
    @Published private(set) var flash: String?
    @Published var offset: Double = 0
    @Published var lineHeights: [Int: CGFloat] = [:]   // satır yükseklikleri (kaydırma hesabı için)

    // Ayarlar (kalıcı)
    @Published var fontSize: Double { didSet { UserDefaults.standard.set(fontSize, forKey: "fontSize") } }
    @Published var corner: Corner { didSet { UserDefaults.standard.set(corner.rawValue, forKey: "corner") } }
    @Published var bgOpacity: Double { didSet { UserDefaults.standard.set(bgOpacity, forKey: "bgOpacity") } }
    @Published var cardWidth: Double { didSet { UserDefaults.standard.set(cardWidth, forKey: "cardWidth") } }
    @Published var visibleLines: Int { didSet { UserDefaults.standard.set(visibleLines, forKey: "visibleLines") } }
    @Published var wordHighlight: Bool { didSet { UserDefaults.standard.set(wordHighlight, forKey: "wordHighlight") } }
    @Published var accent: Color { didSet { saveAccent() } }

    private(set) var synced: [LyricLine] = []
    private(set) var lineTexts: [String] = []
    private var plain: [String] = []
    private var cache: [String: LyricsPayload] = [:]
    private var fetchTask: Task<Void, Never>?
    private var flashTask: Task<Void, Never>?
    private var basePosition: Double = 0
    private var baseDate = Date()
    private var script: NSAppleScript?
    private var pollTimer: Timer?
    private var tickTimer: Timer?

    static let lineSpacing: CGFloat = 6

    private static let appleScriptSource = """
    tell application id "com.spotify.client"
        if player state is stopped then return "STOPPED"
        if player state is playing then
            set playStateText to "playing"
        else
            set playStateText to "paused"
        end if
        set theTrack to current track
        set theSep to character id 31
        return (id of theTrack) & theSep & (name of theTrack) & theSep & (artist of theTrack) & theSep & (album of theTrack) & theSep & ((duration of theTrack) as text) & theSep & ((player position) as text) & theSep & playStateText
    end tell
    """

    override init() {
        let d = UserDefaults.standard
        _fontSize = Published(initialValue: (d.object(forKey: "fontSize") as? Double) ?? 22)
        _corner = Published(initialValue: Corner(rawValue: d.integer(forKey: "corner")) ?? .topRight)
        _bgOpacity = Published(initialValue: (d.object(forKey: "bgOpacity") as? Double) ?? 0.85)
        _cardWidth = Published(initialValue: (d.object(forKey: "cardWidth") as? Double) ?? 420)
        _visibleLines = Published(initialValue: (d.object(forKey: "visibleLines") as? Int) ?? 5)
        _wordHighlight = Published(initialValue: (d.object(forKey: "wordHighlight") as? Bool) ?? true)
        var acc = Color(red: 0.12, green: 0.84, blue: 0.38)
        if let a = d.array(forKey: "accent") as? [Double], a.count == 3 {
            acc = Color(red: a[0], green: a[1], blue: a[2])
        }
        _accent = Published(initialValue: acc)
        super.init()
        script = NSAppleScript(source: Self.appleScriptSource)
    }

    private func saveAccent() {
        if let c = NSColor(accent).usingColorSpace(.sRGB) {
            UserDefaults.standard.set([Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)],
                                      forKey: "accent")
        }
    }

    func start() {
        let p = Timer(timeInterval: 0.5, target: self, selector: #selector(pollTimerFired), userInfo: nil, repeats: true)
        let t = Timer(timeInterval: 0.05, target: self, selector: #selector(tickTimerFired), userInfo: nil, repeats: true)
        RunLoop.main.add(p, forMode: .common)
        RunLoop.main.add(t, forMode: .common)
        pollTimer = p
        tickTimer = t
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(spotifyChanged(_:)),
            name: NSNotification.Name("com.spotify.client.PlaybackStateChanged"), object: nil)
        poll()
    }

    @objc private func pollTimerFired() { poll() }
    @objc private func tickTimerFired() { tick() }
    @objc private func spotifyChanged(_ n: Notification) { poll() }

    // MARK: Görünüm verisi

    var shouldShow: Bool { track != nil || permissionProblem }
    var isPlainOnly: Bool { synced.isEmpty && !plain.isEmpty }

    var headerText: String {
        guard let t = track else { return "Şarkı Sözleri" }
        return "\(t.name) — \(t.artist)"
    }

    var containerHeight: CGFloat {
        CGFloat(visibleLines) * (CGFloat(fontSize) * 1.3 + Self.lineSpacing)
    }

    var panelSize: NSSize {
        NSSize(width: CGFloat(cardWidth) + 28, height: containerHeight + 110)
    }

    func showFlash(_ s: String) {
        flash = s
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard !Task.isCancelled else { return }
            self?.flash = nil
        }
    }

    // MARK: Spotify okuma

    private var position: Double {
        isPlaying ? basePosition + Date().timeIntervalSince(baseDate) : basePosition
    }

    private func num(_ s: String) -> Double {
        Double(s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) ?? 0
    }

    func poll() {
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty
        guard running else { dlog("Spotify çalışmıyor"); clearTrack(); return }
        guard let script else { dlog("AppleScript oluşturulamadı"); clearTrack(); return }

        var err: NSDictionary?
        let result = script.executeAndReturnError(&err)
        if let err {
            let code = (err[NSAppleScript.errorNumber] as? Int) ?? 0
            let msg = (err[NSAppleScript.errorMessage] as? String) ?? "?"
            dlog("AppleScript hatası \(code): \(msg)")
            clearTrack()
            permissionProblem = true
            if code == -1743 || code == -1744 {
                status = "Spotify'a erişim izni yok.\nSistem Ayarları → Gizlilik ve Güvenlik → Otomasyon → SarkiSozleri altında Spotify'ı aç."
            } else {
                status = "Spotify okunamadı (hata \(code)): \(msg)"
            }
            return
        }
        if permissionProblem { permissionProblem = false; status = nil }

        guard let out = result.stringValue else { dlog("AppleScript boş döndü"); return }
        if out == "STOPPED" { dlog("Spotify durdurulmuş (STOPPED)"); clearTrack(); return }
        let p = out.components(separatedBy: "\u{1F}")
        guard p.count >= 7 else { dlog("Beklenmeyen çıktı: \(out)"); return }
        dlog("Spotify: \(p[1]) — \(p[2]) [\(p[6])] süre=\(p[4])")

        let info = TrackInfo(id: p[0], name: p[1], artist: p[2], album: p[3], duration: num(p[4]) / 1000)
        basePosition = num(p[5])
        baseDate = Date()
        let playing = (p[6] == "playing")
        if playing != isPlaying { isPlaying = playing }
        if track?.key != info.key {
            track = info
            loadLyrics(info)
        }
        tick()
    }

    private func clearTrack() {
        fetchTask?.cancel()
        if track != nil { track = nil }
        synced = []
        plain = []
        lineTexts = []
        if currentIndex != -1 { currentIndex = -1 }
        if currentWordIndex != -1 { currentWordIndex = -1 }
        if !permissionProblem, status != nil { status = nil }
    }

    func tick() {
        guard let t = track else { return }
        let pos = position + offset
        var idx = -1
        if !synced.isEmpty {
            var lo = 0, hi = synced.count - 1
            while lo <= hi {
                let mid = (lo + hi) / 2
                if synced[mid].time <= pos { idx = mid; lo = mid + 1 } else { hi = mid - 1 }
            }
        } else if !plain.isEmpty, t.duration > 0 {
            idx = min(plain.count - 1, max(0, Int(pos / t.duration * Double(plain.count))))
        }
        if idx != currentIndex { currentIndex = idx }

        var w = -1
        if idx >= 0, idx < synced.count {
            for (k, word) in synced[idx].words.enumerated() {
                if word.start <= pos { w = k } else { break }
            }
        }
        if w != currentWordIndex { currentWordIndex = w }
    }

    // MARK: Söz yükleme

    func reloadLyrics() {
        guard let t = track else { return }
        cache[t.key] = nil
        loadLyrics(t)
    }

    private func loadLyrics(_ info: TrackInfo) {
        fetchTask?.cancel()
        synced = []
        plain = []
        lineTexts = []
        currentIndex = -1
        currentWordIndex = -1
        offset = 0
        if info.id.hasPrefix("spotify:ad") { status = "Reklam çalıyor…"; return }
        if let cached = cache[info.key] { apply(cached); return }

        status = "Sözler aranıyor…"
        fetchTask = Task { [weak self] in
            let payload = await LrcLib.fetch(info)
            guard let self, !Task.isCancelled, self.track?.key == info.key else { return }
            if case .networkError = payload {} else { self.cache[info.key] = payload }
            self.apply(payload)
        }
    }

    private func apply(_ payload: LyricsPayload) {
        objectWillChange.send()
        switch payload {
        case .synced(let l):
            synced = l
            lineTexts = l.map { $0.text }
            status = nil
            dlog("Söz: senkron \(l.count) satır, gerçek kelime zamanı: \(l.contains { $0.timedWords })")
        case .plain(let l):
            plain = l
            lineTexts = l
            status = nil
            dlog("Söz: düz \(l.count) satır")
        case .instrumental:
            status = "🎵 Enstrümantal parça"
            dlog("Söz: enstrümantal")
        case .notFound:
            status = "Bu şarkı için söz bulunamadı."
            dlog("Söz: bulunamadı")
        case .networkError:
            status = "İnternet yok — sözler alınamadı. Menüden “Sözleri yeniden ara”yı dene."
            dlog("Söz: ağ hatası")
        }
        tick()
    }
}

// MARK: - Genel kısayollar (Carbon hot key)

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var mods: UInt32   // Carbon modifier maskesi
}

enum HotkeyAction: String, CaseIterable, Identifiable {
    case toggle, bigger, smaller, opacityUp, opacityDown, earlier, later, nextCorner, wordToggle, reload, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .toggle: return "Sözleri göster / gizle"
        case .bigger: return "Yazıyı büyüt"
        case .smaller: return "Yazıyı küçült"
        case .opacityUp: return "Arka planı koyulaştır"
        case .opacityDown: return "Arka planı şeffaflaştır"
        case .earlier: return "Sözleri öne al (+0,5 sn)"
        case .later: return "Sözleri geri al (−0,5 sn)"
        case .nextCorner: return "Köşe değiştir"
        case .wordToggle: return "Kelime vurgusunu aç / kapat"
        case .reload: return "Sözleri yeniden ara"
        case .settings: return "Ayarları aç"
        }
    }

    var defaultShortcut: Shortcut {
        let co = UInt32(controlKey | optionKey)
        switch self {
        case .toggle: return Shortcut(keyCode: 37, mods: co)       // L
        case .bigger: return Shortcut(keyCode: 24, mods: co)       // =
        case .smaller: return Shortcut(keyCode: 27, mods: co)      // -
        case .opacityUp: return Shortcut(keyCode: 126, mods: co)   // ↑
        case .opacityDown: return Shortcut(keyCode: 125, mods: co) // ↓
        case .earlier: return Shortcut(keyCode: 124, mods: co)     // →
        case .later: return Shortcut(keyCode: 123, mods: co)       // ←
        case .nextCorner: return Shortcut(keyCode: 40, mods: co)   // K
        case .wordToggle: return Shortcut(keyCode: 13, mods: co)   // W
        case .reload: return Shortcut(keyCode: 15, mods: co)       // R
        case .settings: return Shortcut(keyCode: 43, mods: co)     // ,
        }
    }
}

@MainActor func keyName(_ code: UInt16) -> String {
    let specials: [UInt16: String] = [
        123: "←", 124: "→", 125: "↓", 126: "↑", 36: "↩", 49: "Boşluk", 48: "⇥", 51: "⌫",
        53: "Esc", 117: "⌦", 115: "Home", 119: "End", 116: "PgUp", 121: "PgDn",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"
    ]
    if let s = specials[code] { return s }
    guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
          let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return "#\(code)" }
    let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
    var dead: UInt32 = 0
    var length = 0
    var chars = [UniChar](repeating: 0, count: 4)
    let status = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> OSStatus in
        guard let base = raw.baseAddress else { return -1 }
        let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
        return UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                              OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
    }
    guard status == noErr, length > 0 else { return "#\(code)" }
    return String(utf16CodeUnits: chars, count: length).uppercased(with: Locale(identifier: "tr_TR"))
}

@MainActor func shortcutDisplay(_ s: Shortcut) -> String {
    var r = ""
    if s.mods & UInt32(controlKey) != 0 { r += "⌃" }
    if s.mods & UInt32(optionKey) != 0 { r += "⌥" }
    if s.mods & UInt32(shiftKey) != 0 { r += "⇧" }
    if s.mods & UInt32(cmdKey) != 0 { r += "⌘" }
    return r + keyName(UInt16(s.keyCode))
}

@MainActor var activeHotkeyManager: HotkeyManager?

private func hotKeyHandler(_ next: EventHandlerCallRef?, _ event: EventRef?, _ user: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
    var hk = EventHotKeyID()
    let st = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                               nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
    guard st == noErr else { return st }
    let id = hk.id
    Task { @MainActor in activeHotkeyManager?.fire(id) }
    return noErr
}

@MainActor
final class HotkeyManager: ObservableObject {
    @Published private(set) var shortcuts: [String: Shortcut] = [:]
    @Published private(set) var recording: HotkeyAction?
    @Published private(set) var failed: Set<String> = []
    var onAction: (@MainActor (HotkeyAction) -> Void)?

    private var refs: [EventHotKeyRef] = []
    private var monitor: Any?

    init() {
        if let data = UserDefaults.standard.data(forKey: "shortcuts"),
           let dict = try? JSONDecoder().decode([String: Shortcut].self, from: data) {
            shortcuts = dict
        } else {
            var d: [String: Shortcut] = [:]
            for a in HotkeyAction.allCases { d[a.rawValue] = a.defaultShortcut }
            shortcuts = d
        }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotKeyHandler, 1, &spec, nil, nil)
        activeHotkeyManager = self
        registerAll()
    }

    func label(for a: HotkeyAction) -> String {
        if recording == a { return "Tuşa bas…" }
        guard let s = shortcuts[a.rawValue] else { return "Yok" }
        return shortcutDisplay(s)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(shortcuts) {
            UserDefaults.standard.set(data, forKey: "shortcuts")
        }
    }

    func resetDefaults() {
        stopRecording(reregister: false)
        var d: [String: Shortcut] = [:]
        for a in HotkeyAction.allCases { d[a.rawValue] = a.defaultShortcut }
        shortcuts = d
        save()
        registerAll()
    }

    func registerAll() {
        unregisterAll()
        var bad: Set<String> = []
        for (i, a) in HotkeyAction.allCases.enumerated() {
            guard let s = shortcuts[a.rawValue] else { continue }
            var ref: EventHotKeyRef?
            let hid = EventHotKeyID(signature: OSType(0x53534F5A), id: UInt32(i + 1))
            let st = RegisterEventHotKey(s.keyCode, s.mods, hid, GetApplicationEventTarget(), 0, &ref)
            if st == noErr, let ref {
                refs.append(ref)
            } else {
                bad.insert(a.rawValue)
                dlog("Kısayol alınamadı: \(a.title) (\(st))")
            }
        }
        failed = bad
    }

    private func unregisterAll() {
        for r in refs { UnregisterEventHotKey(r) }
        refs.removeAll()
    }

    func fire(_ id: UInt32) {
        let i = Int(id) - 1
        guard recording == nil, HotkeyAction.allCases.indices.contains(i) else { return }
        onAction?(HotkeyAction.allCases[i])
    }

    // MARK: Kısayol kaydetme

    func startRecording(_ a: HotkeyAction) {
        stopRecording(reregister: false)
        recording = a
        unregisterAll()   // kaydederken mevcut kısayollar tuşu yutmasın
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = event.keyCode
            let flags = event.modifierFlags.rawValue
            MainActor.assumeIsolated {
                activeHotkeyManager?.record(code: code, flags: flags)
            }
            return nil
        }
    }

    func stopRecording(reregister: Bool = true) {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        if recording != nil { recording = nil }
        if reregister { registerAll() }
    }

    func record(code: UInt16, flags: UInt) {
        guard let a = recording else { return }
        let m = NSEvent.ModifierFlags(rawValue: flags)
        let hasMods = !m.intersection([.command, .option, .control, .shift]).isEmpty

        if code == 53 && !hasMods { stopRecording(); return }                       // Esc: iptal
        if (code == 51 || code == 117) && !hasMods {                                // ⌫: sil
            shortcuts[a.rawValue] = nil
            save()
            stopRecording()
            return
        }

        var carbon: UInt32 = 0
        if m.contains(.command) { carbon |= UInt32(cmdKey) }
        if m.contains(.option) { carbon |= UInt32(optionKey) }
        if m.contains(.control) { carbon |= UInt32(controlKey) }
        if m.contains(.shift) { carbon |= UInt32(shiftKey) }
        let fKeys: Set<UInt16> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        guard (carbon & ~UInt32(shiftKey)) != 0 || fKeys.contains(code) else {
            NSSound.beep()   // ⌘, ⌥ veya ⌃ ile birlikte basılmalı (F tuşları hariç)
            return
        }

        let s = Shortcut(keyCode: UInt32(code), mods: carbon)
        for (k, v) in shortcuts where v == s { shortcuts[k] = nil }   // aynı kısayol başka işte varsa kaldır
        shortcuts[a.rawValue] = s
        save()
        stopRecording()
    }
}

// MARK: - Arayüz: sözler kartı

struct Blur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct HeightsKey: PreferenceKey {
    static let defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// Tüm satırları alt alta dizer, aktif satırı ortaya getirecek şekilde yumuşakça kaydırır.
struct LyricsScroller: View {
    @ObservedObject var c: LyricsController

    var body: some View {
        let texts = c.lineTexts
        let h = c.containerHeight
        VStack(alignment: .leading, spacing: LyricsController.lineSpacing) {
            ForEach(texts.indices, id: \.self) { i in
                line(i, texts[i])
                    .background(GeometryReader { g in
                        Color.clear.preference(key: HeightsKey.self, value: [i: g.size.height])
                    })
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .offset(y: scrollOffset(containerHeight: h))
        .frame(height: h, alignment: .top)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .mask(fade)
        .onPreferenceChange(HeightsKey.self) { [c] new in
            MainActor.assumeIsolated {
                if c.lineHeights != new { c.lineHeights = new }
            }
        }
        .animation(.spring(response: 0.55, dampingFraction: 0.85), value: c.currentIndex)
    }

    private var fade: some View {
        LinearGradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .black, location: 0.18),
            .init(color: .black, location: 0.82),
            .init(color: .clear, location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }

    private func scrollOffset(containerHeight h: CGFloat) -> CGFloat {
        let a = max(c.currentIndex, 0)
        var y: CGFloat = 0
        for j in 0..<a { y += (c.lineHeights[j] ?? 0) + LyricsController.lineSpacing }
        let cur = c.lineHeights[a] ?? 0
        return h * 0.42 - y - cur / 2
    }

    private func line(_ i: Int, _ text: String) -> some View {
        let isCur = i == c.currentIndex
        let dist = abs(i - max(c.currentIndex, 0))
        return lineContent(i, text)
            .font(.system(size: c.fontSize, weight: .bold, design: .rounded))
            .foregroundColor(isCur ? .white : .white.opacity(dist <= 1 ? 0.45 : 0.25))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .scaleEffect(isCur ? 1 : 0.86, anchor: .leading)
            .shadow(color: .black.opacity(0.55), radius: 3, x: 0, y: 1)
    }

    @ViewBuilder
    private func lineContent(_ i: Int, _ text: String) -> some View {
        if i == c.currentIndex, c.wordHighlight, i < c.synced.count, !c.synced[i].words.isEmpty {
            karaoke(c.synced[i])
        } else {
            Text(text)
        }
    }

    /// Söylenen kelimeler beyaz, o an söylenen kelime vurgu renginde, gelecekler soluk.
    private func karaoke(_ l: LyricLine) -> Text {
        let cw = c.currentWordIndex
        var result = Text("")
        for (k, w) in l.words.enumerated() {
            let color: Color = k < cw ? .white : (k == cw ? c.accent : .white.opacity(0.38))
            let piece = k == l.words.count - 1 ? w.text : w.text + " "
            result = result + Text(piece).foregroundColor(color)
        }
        return result
    }
}

struct LyricsView: View {
    @ObservedObject var c: LyricsController

    var body: some View {
        card
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: c.corner.alignment)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: c.isPlaying ? "music.note" : "pause.fill")
                    .font(.system(size: 10, weight: .bold))
                Text(c.headerText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if let f = c.flash {
                    Text(f).foregroundColor(.white.opacity(0.9))
                } else if c.offset != 0 {
                    Text(String(format: "%+.1f sn", c.offset))
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.white.opacity(0.6))
            .shadow(color: .black.opacity(0.5), radius: 2, x: 0, y: 1)

            if let s = c.status {
                Text(s)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                    .shadow(color: .black.opacity(0.5), radius: 2, x: 0, y: 1)
                    .padding(.vertical, 4)
            } else {
                LyricsScroller(c: c)
                if c.isPlainOnly {
                    Text("Senkron söz yok · satır tahmini")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(.white.opacity(0.4))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: CGFloat(c.cardWidth), alignment: .leading)
        .background(ZStack { Blur(); Color.black.opacity(0.35) }.opacity(c.bgOpacity))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(Color.white.opacity(0.12 * c.bgOpacity), lineWidth: 1))
        .shadow(color: .black.opacity(0.35 * c.bgOpacity), radius: 10, y: 4)
    }
}

// MARK: - Arayüz: ayarlar penceresi

struct SettingsView: View {
    @ObservedObject var c: LyricsController
    @ObservedObject var hk: HotkeyManager

    var body: some View {
        Form {
            Section("Görünüm") {
                HStack {
                    Text("Arka plan opaklığı")
                    Slider(value: $c.bgOpacity, in: 0...1)
                    Text(verbatim: "%\(Int((c.bgOpacity * 100).rounded()))")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
                HStack {
                    Text("Yazı boyutu")
                    Slider(value: $c.fontSize, in: 12...44, step: 1)
                    Text(verbatim: "\(Int(c.fontSize))")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
                HStack {
                    Text("Kart genişliği")
                    Slider(value: $c.cardWidth, in: 280...760, step: 10)
                    Text(verbatim: "\(Int(c.cardWidth))")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
                Stepper("Görünen satır sayısı: \(c.visibleLines)", value: $c.visibleLines, in: 3...9)
                Picker("Konum", selection: $c.corner) {
                    ForEach(Corner.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }

            Section("Kelime kelime vurgulama") {
                Toggle("Kelimeleri şarkıyla birlikte vurgula", isOn: $c.wordHighlight)
                ColorPicker("Vurgu rengi", selection: $c.accent, supportsOpacity: false)
                Text("Kelime zamanı olan şarkılarda tam senkron çalışır. Olmayanlarda satır süresine göre tahmin edilir.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section("Kısayollar (her yerden çalışır)") {
                ForEach(HotkeyAction.allCases) { a in
                    HStack {
                        Text(a.title)
                        Spacer()
                        if hk.failed.contains(a.rawValue) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                                .help("Bu kısayol başka bir uygulama tarafından kullanılıyor, başka bir tuş seç.")
                        }
                        Button(action: { hk.startRecording(a) }) {
                            Text(hk.label(for: a))
                                .frame(minWidth: 96)
                        }
                    }
                }
                Text("Değiştirmek için düğmeye tıkla, yeni tuş kombinasyonuna bas (⌘, ⌥ veya ⌃ ile). Esc: iptal · ⌫: kısayolu sil.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Button("Varsayılan kısayollara dön") { hk.resetDefaults() }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 720)
    }
}

// MARK: - Uygulama

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    private var controller: LyricsController!
    private var hotkeys: HotkeyManager!
    private var panel: NSPanel!
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem!
    private var cancellables = Set<AnyCancellable>()
    private var userVisible = true
    private var hideWhenPaused = UserDefaults.standard.bool(forKey: "hideWhenPaused")

    private var toggleItem: NSMenuItem!
    private var pausedItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    private var offsetInfoItem: NSMenuItem!
    private var cornerItems: [NSMenuItem] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        dlog("===== Uygulama başladı (v1.1) =====")
        controller = LyricsController()
        hotkeys = HotkeyManager()
        hotkeys.onAction = { [weak self] a in self?.perform(a) }

        setupPanel()
        setupStatusItem()

        controller.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.relayout() }
            }
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(
            self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)

        controller.start()
        relayout()
    }

    // MARK: Kısayol eylemleri

    private func perform(_ a: HotkeyAction) {
        let c: LyricsController = controller
        switch a {
        case .toggle:
            userVisible.toggle()
            relayout()
        case .bigger:
            c.fontSize = min(44, c.fontSize + 2)
            c.showFlash("Yazı \(Int(c.fontSize))")
        case .smaller:
            c.fontSize = max(12, c.fontSize - 2)
            c.showFlash("Yazı \(Int(c.fontSize))")
        case .opacityUp:
            c.bgOpacity = min(1, ((c.bgOpacity + 0.1) * 10).rounded() / 10)
            c.showFlash("Arka plan %\(Int((c.bgOpacity * 100).rounded()))")
        case .opacityDown:
            c.bgOpacity = max(0, ((c.bgOpacity - 0.1) * 10).rounded() / 10)
            c.showFlash("Arka plan %\(Int((c.bgOpacity * 100).rounded()))")
        case .earlier:
            c.offset += 0.5
            c.tick()
            c.showFlash(String(format: "Zamanlama %+.1f sn", c.offset))
        case .later:
            c.offset -= 0.5
            c.tick()
            c.showFlash(String(format: "Zamanlama %+.1f sn", c.offset))
        case .nextCorner:
            c.corner = c.corner.next
        case .wordToggle:
            c.wordHighlight.toggle()
            c.showFlash(c.wordHighlight ? "Kelime vurgusu açık" : "Kelime vurgusu kapalı")
        case .reload:
            c.reloadLyrics()
        case .settings:
            openSettings()
        }
    }

    // MARK: Panel

    private func setupPanel() {
        let size = controller.panelSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.appearance = NSAppearance(named: .darkAqua)

        let host = NSHostingView(rootView: LyricsView(c: controller))
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        p.contentView = host
        panel = p
    }

    @objc private func screenChanged() { relayout() }

    private func relayout() {
        let pausedHidden = hideWhenPaused && controller.track != nil && !controller.isPlaying
        guard userVisible, controller.shouldShow, !pausedHidden else {
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let vf = screen.visibleFrame
        let s = controller.panelSize
        let origin: NSPoint
        switch controller.corner {
        case .topRight: origin = NSPoint(x: vf.maxX - s.width, y: vf.maxY - s.height)
        case .topLeft: origin = NSPoint(x: vf.minX, y: vf.maxY - s.height)
        case .bottomRight: origin = NSPoint(x: vf.maxX - s.width, y: vf.minY)
        case .bottomLeft: origin = NSPoint(x: vf.minX, y: vf.minY)
        }
        let frame = NSRect(origin: origin, size: s)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    // MARK: Ayarlar penceresi

    @objc private func openSettings() {
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView(c: controller, hk: hotkeys))
            let w = NSWindow(contentViewController: host)
            w.title = "Şarkı Sözleri — Ayarlar"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if hotkeys.recording != nil { hotkeys.stopRecording() }
    }

    // MARK: Menü çubuğu

    private func item(_ title: String, _ action: Selector?, tag: Int = 0, key: String = "") -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
        it.target = self
        it.tag = tag
        return it
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            let img = NSImage(systemSymbolName: "quote.bubble.fill", accessibilityDescription: "Şarkı Sözleri")
            img?.isTemplate = true
            button.image = img
        }

        let menu = NSMenu()
        menu.delegate = self

        toggleItem = item("Sözleri Gizle", #selector(toggleVisible))
        menu.addItem(toggleItem)
        pausedItem = item("Duraklatınca Gizle", #selector(togglePaused))
        menu.addItem(pausedItem)
        menu.addItem(.separator())
        menu.addItem(item("Ayarlar ve Kısayollar…", #selector(openSettings), key: ","))

        let cornerMenu = NSMenu()
        for c in Corner.allCases {
            let it = item(c.title, #selector(setCorner(_:)), tag: c.rawValue)
            cornerItems.append(it)
            cornerMenu.addItem(it)
        }
        let cornerParent = NSMenuItem(title: "Konum", action: nil, keyEquivalent: "")
        cornerParent.submenu = cornerMenu
        menu.addItem(cornerParent)

        let timingMenu = NSMenu()
        offsetInfoItem = NSMenuItem(title: "Kayma: 0.0 sn", action: nil, keyEquivalent: "")
        offsetInfoItem.isEnabled = false
        timingMenu.addItem(offsetInfoItem)
        timingMenu.addItem(.separator())
        timingMenu.addItem(item("Sözler geride kalıyor (0,5 sn öne al)", #selector(offsetChange(_:)), tag: 1))
        timingMenu.addItem(item("Sözler önde gidiyor (0,5 sn geri al)", #selector(offsetChange(_:)), tag: -1))
        timingMenu.addItem(item("Sıfırla", #selector(offsetChange(_:)), tag: 0))
        let timingParent = NSMenuItem(title: "Zamanlama", action: nil, keyEquivalent: "")
        timingParent.submenu = timingMenu
        menu.addItem(timingParent)

        menu.addItem(item("Sözleri Yeniden Ara", #selector(reload)))
        menu.addItem(.separator())
        loginItem = item("Girişte Başlat", #selector(toggleLogin))
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Çıkış", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        statusItem.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) { refreshMenuStates() }

    private func refreshMenuStates() {
        toggleItem.title = userVisible ? "Sözleri Gizle" : "Sözleri Göster"
        pausedItem.state = hideWhenPaused ? .on : .off
        for it in cornerItems { it.state = it.tag == controller.corner.rawValue ? .on : .off }
        offsetInfoItem.title = String(format: "Kayma: %+.1f sn", controller.offset)
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func toggleVisible() {
        userVisible.toggle()
        relayout()
    }

    @objc private func togglePaused() {
        hideWhenPaused.toggle()
        UserDefaults.standard.set(hideWhenPaused, forKey: "hideWhenPaused")
        relayout()
    }

    @objc private func setCorner(_ sender: NSMenuItem) {
        controller.corner = Corner(rawValue: sender.tag) ?? .topRight
    }

    @objc private func offsetChange(_ sender: NSMenuItem) {
        if sender.tag == 0 { controller.offset = 0 } else { controller.offset += 0.5 * Double(sender.tag) }
        controller.tick()
    }

    @objc private func reload() { controller.reloadLyrics() }

    @objc private func toggleLogin() {
        let s = SMAppService.mainApp
        do {
            if s.status == .enabled { try s.unregister() } else { try s.register() }
        } catch {
            NSSound.beep()
        }
    }
}

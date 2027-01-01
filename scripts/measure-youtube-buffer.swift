// YouTubeライブ等をWKWebViewで長時間再生し、MSEバッファの肥大と
// WebKit子プロセスのCPUを定期記録する計測用ハーネス（製品コードとは無関係）。
//
// 使い方:
//   swiftc -O -o /tmp/measure-youtube-buffer scripts/measure-youtube-buffer.swift
//   /tmp/measure-youtube-buffer <URL> [計測間隔秒] [ペイン数] [CSVパス] [ペイン幅px]
// 例（同じ配信を6ペインで同時再生）:
//   /tmp/measure-youtube-buffer "https://www.youtube.com/watch?v=xxxxx" 30 6
//
// ペイン数省略時は1ペイン。窓の中にペインを並べて表示し、全ペインに同じURLを読み込みます。
// Ctrl-Cで終了すると要約を表示し、CSVが残ります。
// 見るべき指標:
//   behind_s      : 再生位置からバッファ開始位置までの秒数。増加し続ければ肥大、
//                   一定に収束すればプレーヤー自身が追い出している。
//   ms_type       : MMS / MS(blob) 等。ManagedMediaSource を使っているかの判定。
//   removedSeconds: プレーヤー自身が remove() で削除した累計秒数。
//   cpu_pct       : この計測で増えたWebKit子プロセスの区間CPU使用率（全ペイン合算）。

import AppKit
import Foundation
import WebKit

// アプリ本体と同じユーザーエージェント文字列（WebViewPaneView.swift と合わせる）。
let appUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.2 Safari/605.1.15"

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("usage: measure-youtube-buffer <URL> [interval-sec] [pane-count] [csv-path]\n", stderr)
    exit(2)
}
let targetURL = args[1]
let interval: TimeInterval = args.count > 2 ? (Double(args[2]) ?? 30) : 30
var paneCount = 1
let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
var csvPath = "measurement-\(stamp).csv"
if args.count > 3 {
    if let n = Int(args[3]), n >= 1 {
        paneCount = n
        if args.count > 4 { csvPath = args[4] }
    } else {
        csvPath = args[3]
    }
}
let tileWidthArg: Double = (args.count > 5 ? (Double(args[5]) ?? 0) : 0)
let start = Date()

func elapsed() -> TimeInterval { Date().timeIntervalSince(start) }

// MARK: - ドキュメント開始時に仕込む計測フック（再生には介入しない）

let hookScript = """
(() => {
  if (window.__measureCounters) return;
  const c = { appendCount: 0, appendErrors: 0, removeCount: 0, removedSeconds: 0, lastRemoveAt: 0, sbTypes: {} };
  window.__measureCounters = c;
  const wrapBuffer = (name) => {
    const Ctor = window[name];
    if (!Ctor || !Ctor.prototype) return;
    const proto = Ctor.prototype;
    if (typeof proto.appendBuffer === 'function' && !proto.__measureWrapped) {
      const origAppend = proto.appendBuffer;
      proto.appendBuffer = function(...a) {
        c.appendCount++;
        try { return origAppend.apply(this, a); } catch (e) { c.appendErrors++; throw e; }
      };
      if (typeof proto.remove === 'function') {
        const origRemove = proto.remove;
        proto.remove = function(s, e) {
          const r = origRemove.apply(this, arguments);
          c.removeCount++;
          if (isFinite(s) && isFinite(e)) c.removedSeconds += Math.max(0, e - s);
          c.lastRemoveAt = Date.now();
          return r;
        };
      }
      proto.__measureWrapped = true;
    }
  };
  const wrapMediaSource = (name) => {
    const Ctor = window[name];
    if (!Ctor || !Ctor.prototype || typeof Ctor.prototype.addSourceBuffer !== 'function') return;
    if (Ctor.prototype.__measureAddWrapped) return;
    const orig = Ctor.prototype.addSourceBuffer;
    Ctor.prototype.addSourceBuffer = function(mime) {
      const key = name + ':' + String(mime);
      c.sbTypes[key] = (c.sbTypes[key] || 0) + 1;
      return orig.apply(this, arguments);
    };
    Ctor.prototype.__measureAddWrapped = true;
  };
  wrapBuffer('SourceBuffer');
  wrapBuffer('ManagedSourceBuffer');
  wrapMediaSource('MediaSource');
  wrapMediaSource('ManagedMediaSource');
})();
"""

let metricsScript = """
(() => {
  const pick = () => document.querySelector('#movie_player video') || document.querySelector('#shorts-player video');
  const rangesOf = (el) => {
    if (!el || !el.buffered) return null;
    const r = [];
    for (let i = 0; i < el.buffered.length; i++) r.push([el.buffered.start(i), el.buffered.end(i)]);
    return r;
  };
  const v = pick();
  let msType = 'none';
  if (v) {
    if (v.srcObject) {
      msType = (window.ManagedMediaSource && v.srcObject instanceof window.ManagedMediaSource) ? 'MMS' : 'MS(srcObject)';
    } else if (v.src && v.src.indexOf('blob:') === 0) {
      msType = 'MS(blob)';
    } else {
      msType = 'src:' + String(v.src || '').slice(0, 60);
    }
  }
  const c = window.__measureCounters || {};
  const out = {
    url: location.href,
    hidden: document.hidden,
    msType: msType,
    counters: c,
    main: v ? {
      currentTime: v.currentTime,
      duration: isFinite(v.duration) ? v.duration : -1,
      buffered: rangesOf(v),
      paused: v.paused,
      seeking: v.seeking,
      ended: v.ended,
      muted: v.muted,
      volume: v.volume,
      readyState: v.readyState,
      networkState: v.networkState,
      width: v.videoWidth,
      height: v.videoHeight
    } : null,
    videoCount: document.querySelectorAll('video').length
  };
  return JSON.stringify(out);
})()
"""

// WKWebViewでは音声付き自動再生が止まるため、計測開始直後はミュートで再生を試みる。
// バッファ/CPUの計測には音声の有無は影響しない。
let autoPlayScript = """
(() => {
  try {
    const player = document.getElementById('movie_player');
    const v = document.querySelector('#movie_player video') || document.querySelector('#shorts-player video');
    if (player && player.playVideo) { if (player.mute) player.mute(); player.playVideo(); }
    if (v && v.paused) { v.muted = true; const r = v.play(); if (r && r.catch) r.catch(() => {}); }
    return 'attempted';
  } catch (e) { return 'error:' + e; }
})()
"""

// 最高画質レンジを指定する（高ビットレート条件の再現用）。
let qualityScript = """
(() => {
  try {
    const p = document.getElementById('movie_player');
    if (p && p.setPlaybackQualityRange) { p.setPlaybackQualityRange('highres'); return p.getPlaybackQuality ? p.getPlaybackQuality() : 'set'; }
    return 'noapi';
  } catch (e) { return 'error:' + e; }
})()
"""

// MARK: - WebKit子プロセスの発見とCPU/メモリ取得

struct ProcInfo { var cpuSeconds: Double; var rssKB: Int; var kind: String }

func parsePsTime(_ s: String) -> Double? {
    // "mm:ss.cc" or "hh:mm:ss.cc" or "d-hh:mm:ss.cc" のみ受け付け、形式外は nil とする（呼び出し側でスキップ）。
    var total: Double = 0
    var rest = s
    if let dash = rest.firstIndex(of: "-") {
        guard let days = Double(rest[..<dash]) else { return nil }
        total += days * 86400
        rest = String(rest[rest.index(after: dash)...])
    }
    let rawParts = rest.split(separator: ":", omittingEmptySubsequences: false)
    guard rawParts.count == 2 || rawParts.count == 3 else { return nil }
    for raw in rawParts {
        guard let p = Double(raw) else { return nil }
        total = total * 60 + p
    }
    return total
}

func webkitProcesses() -> [Int32: ProcInfo] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/ps")
    process.arguments = ["-axo", "pid=,time=,rss=,args="]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    do { try process.run() } catch { return [:] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(data: data, encoding: .utf8) ?? ""
    var result: [Int32: ProcInfo] = [:]
    for line in text.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var kind: String? = nil
        if trimmed.contains("com.apple.WebKit.GPU.xpc") { kind = "GPU" }
        else if trimmed.contains("com.apple.WebKit.WebContent.xpc") { kind = "WebContent" }
        else if trimmed.contains("com.apple.WebKit.Networking.xpc") { kind = "Networking" }
        guard let kind else { continue }
        let fields = trimmed.split(separator: " ", maxSplits: 3)
        guard fields.count >= 3, let pid = Int32(fields[0]), let rss = Int(fields[2]),
              let cpuSeconds = parsePsTime(String(fields[1])) else { continue }
        result[pid] = ProcInfo(cpuSeconds: cpuSeconds, rssKB: rss, kind: kind)
    }
    return result
}

@MainActor
final class ProcTracker {
    // 制約: 起動前に存在したWebKitプロセスを除外するため、計測中に別アプリが起動した
    // WebKitプロセスも対象に入り得る。長時間計測ではこの点に注意する。
    private let baselinePIDs = Set(webkitProcesses().keys)
    private(set) var tracked: [Int32: ProcInfo] = [:]
    private var lastPollWall = Date()
    private var lastCPUTimes: [Int32: Double] = [:]

    func update() -> (cpuPct: Double, rssMB: Double, summary: String) {
        let wall = Date()
        let dt = max(wall.timeIntervalSince(lastPollWall), 0.001)
        let current = webkitProcesses()
        var deltaCPU = 0.0
        var rssKB = 0
        var parts: [String] = []
        for (pid, info) in current where !baselinePIDs.contains(pid) {
            tracked[pid] = info
            rssKB += info.rssKB
            if let prev = lastCPUTimes[pid] { deltaCPU += max(info.cpuSeconds - prev, 0) }
            lastCPUTimes[pid] = info.cpuSeconds
            parts.append("\(info.kind)#\(pid)=\(Int(info.cpuSeconds))s")
        }
        for pid in Array(tracked.keys) where current[pid] == nil {
            tracked.removeValue(forKey: pid)
            lastCPUTimes.removeValue(forKey: pid)
        }
        lastPollWall = wall
        return (deltaCPU / dt * 100, Double(rssKB) / 1024, parts.joined(separator: " "))
    }
}

let tracker = MainActor.assumeIsolated { ProcTracker() }

// MARK: - CSV出力

let csvHeader = "elapsed_s,pane,iso,currentTime,duration,width,height,bufStart0,bufEndLast,behind_s,ahead_s,paused,muted,seeking,msType,appendCount,appendErrors,removeCount,removedSeconds,lastRemoveAgo_s,videoCount,cpu_pct,rss_mb,procs\n"
if !FileManager.default.fileExists(atPath: csvPath) {
    do {
        try csvHeader.write(toFile: csvPath, atomically: true, encoding: .utf8)
    } catch {
        fputs("CSVを作成できませんでした: \(csvPath) (\(error.localizedDescription))\n", stderr)
        exit(1)
    }
}
var csvWarningShown = false
func appendCSV(_ line: String) {
    if let handle = try? FileHandle(forWritingTo: URL(fileURLWithPath: csvPath)) {
        handle.seekToEndOfFile()
        if let data = line.data(using: .utf8) { handle.write(data) }
        try? handle.close()
    } else if !csvWarningShown {
        csvWarningShown = true
        fputs("CSVへ書き込めませんでした（以降の警告は省略）: \(csvPath)\n", stderr)
    }
}

// MARK: - WebViewと小窓（ペイン数分を並べる）

let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.activate(ignoringOtherApps: true)

final class NavDelegate: NSObject, WKNavigationDelegate {
    var paneIndex = 0
    var onFinish: (() -> Void)?
    var targetURL: URL?
    var loadFailures = 0
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        print("[\(Int(elapsed()))s] pane\(paneIndex) load finished: \(webView.url?.absoluteString ?? "?")")
        onFinish?()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        print("[\(Int(elapsed()))s] pane\(paneIndex) load failed: \(error.localizedDescription)")
        retryLoad(webView)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        print("[\(Int(elapsed()))s] pane\(paneIndex) load failed: \(error.localizedDescription)")
        retryLoad(webView)
    }
    private func retryLoad(_ webView: WKWebView) {
        // 一時的な失敗に備えて最大3回まで再読み込みする。それ以上は手動でCtrl-C終了する前提。
        loadFailures += 1
        guard loadFailures <= 3, let targetURL else { return }
        webView.load(URLRequest(url: targetURL))
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        print("[\(Int(elapsed()))s] pane\(paneIndex) WebContent process terminated")
        webView.reload()
    }
}

let tileWidth = tileWidthArg > 0 ? tileWidthArg : 480.0
let tileHeight = tileWidth * 9.0 / 16.0
let columns = max(1, Int(ceil(sqrt(Double(paneCount)))))
let rows = max(1, (paneCount + columns - 1) / columns)
let windowSize = NSSize(width: tileWidth * Double(columns), height: tileHeight * Double(rows))

let container = NSView(frame: NSRect(origin: .zero, size: windowSize))
var delegates: [NavDelegate] = []
var webViews: [WKWebView] = []

for index in 0..<paneCount {
    let configuration = WKWebViewConfiguration()
    configuration.userContentController.addUserScript(
        WKUserScript(source: hookScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    let preferences = WKPreferences()
    preferences.isElementFullscreenEnabled = true
    configuration.preferences = preferences
    configuration.websiteDataStore = WKWebsiteDataStore.default()

    let col = index % columns
    let row = index / columns
    let frame = NSRect(
        x: tileWidth * Double(col),
        y: windowSize.height - tileHeight * Double(row + 1),
        width: tileWidth, height: tileHeight)
    let webView = WKWebView(frame: frame, configuration: configuration)
    webView.customUserAgent = appUserAgent
    let delegate = NavDelegate()
    delegate.paneIndex = index
    webView.navigationDelegate = delegate
    delegates.append(delegate)
    webViews.append(webView)
    container.addSubview(webView)
}

let window = NSWindow(
    contentRect: NSRect(x: 40, y: 40, width: windowSize.width, height: windowSize.height),
    styleMask: [.titled, .closable, .resizable],
    backing: .buffered, defer: false)
window.title = "MSE buffer measurement x\(paneCount) (Ctrl-C to stop)"
window.contentView = container
window.makeKeyAndOrderFront(nil)

@MainActor
func clickViewCenter(_ view: WKWebView) {
    guard NSApplication.shared.isActive, view.window?.isKeyWindow == true else { return }
    let center = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    let source = CGEventSource(stateID: .hidSystemState)
    if let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: center, mouseButton: .left),
       let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: center, mouseButton: .left) {
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }
}

@MainActor
func poll() {
    let procs = tracker.update()
    for (index, view) in webViews.enumerated() {
        view.evaluateJavaScript(metricsScript) { result, error in
            guard let jsonText = result as? String,
                  let data = jsonText.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                print("[\(Int(elapsed()))s] pane\(index) metrics unavailable: \(String(describing: error))")
                return
            }
            let main = obj["main"] as? [String: Any]
            let counters = obj["counters"] as? [String: Any] ?? [:]
            let buffered = main?["buffered"] as? [[Double]]
            let currentTime = main?["currentTime"] as? Double ?? -1
            let start0 = buffered?.first?.first ?? -1
            let endLast = buffered?.last?.last ?? -1
            let behind = (start0 >= 0 && currentTime >= 0) ? currentTime - start0 : -1
            let ahead = (endLast >= 0 && currentTime >= 0) ? endLast - currentTime : -1
            let lastRemoveAt = (counters["lastRemoveAt"] as? Double) ?? 0
            let lastRemoveAgo = lastRemoveAt > 0 ? (Date().timeIntervalSince1970 * 1000 - lastRemoveAt) / 1000 : -1
            let iso = ISO8601DateFormatter().string(from: Date())
            let line = [
                String(format: "%.0f", elapsed()),
                String(index),
                iso,
                String(format: "%.2f", currentTime),
                String(format: "%.2f", (main?["duration"] as? Double) ?? -1),
                String(format: "%d", (main?["width"] as? Int) ?? 0),
                String(format: "%d", (main?["height"] as? Int) ?? 0),
                String(format: "%.2f", start0),
                String(format: "%.2f", endLast),
                String(format: "%.2f", behind),
                String(format: "%.2f", ahead),
                String(describing: main?["paused"] as? Bool ?? false),
                String(describing: main?["muted"] as? Bool ?? false),
                String(describing: main?["seeking"] as? Bool ?? false),
                (obj["msType"] as? String ?? "").replacingOccurrences(of: ",", with: ";"),
                String(format: "%d", (counters["appendCount"] as? Int) ?? 0),
                String(format: "%d", (counters["appendErrors"] as? Int) ?? 0),
                String(format: "%d", (counters["removeCount"] as? Int) ?? 0),
                String(format: "%.1f", (counters["removedSeconds"] as? Double) ?? 0),
                String(format: "%.0f", lastRemoveAgo),
                String(format: "%d", (obj["videoCount"] as? Int) ?? 0),
                String(format: "%.1f", procs.cpuPct),
                String(format: "%.0f", procs.rssMB),
                procs.summary.replacingOccurrences(of: ",", with: ";")
            ].joined(separator: ",")
            appendCSV(line + "\n")
            print("[\(Int(elapsed()))s] pane\(index) t=\(Int(currentTime))s behind=\(behind >= 0 ? Int(behind) : -1)s ahead=\(ahead >= 0 ? Int(ahead) : -1)s ms=\(obj["msType"] ?? "?") remove=\(counters["removeCount"] ?? 0)/\(Int((counters["removedSeconds"] as? Double) ?? 0))s appendErr=\(counters["appendErrors"] ?? 0) cpuAll=\(String(format: "%.1f", procs.cpuPct))% rssAll=\(Int(procs.rssMB))MB")
            if (main?["paused"] as? Bool) == true && currentTime < 1 && elapsed() < 180 {
                view.evaluateJavaScript(autoPlayScript, completionHandler: nil)
                clickViewCenter(view)
            }
            if elapsed() < 180 {
                view.evaluateJavaScript(qualityScript, completionHandler: nil)
            }
        }
    }
}

var pollTimer: Timer?
var pollingStarted = false
for (index, delegate) in delegates.enumerated() {
    let view = webViews[index]
    delegate.onFinish = {
        if !pollingStarted {
            pollingStarted = true
            pollTimer = Timer.scheduledTimer(withTimeInterval: max(interval, 5), repeats: true) { _ in
                MainActor.assumeIsolated { poll() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { poll() } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            view.evaluateJavaScript(autoPlayScript) { result, error in
                print("[\(Int(elapsed()))s] pane\(index) autoplay attempt: \(String(describing: result)) \(String(describing: error))")
            }
        }
    }
}

let signalSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
signalSource.setEventHandler {
    let summary = MainActor.assumeIsolated {
        tracker.tracked.values.map { "\($0.kind)=\(Int($0.cpuSeconds))s" }.joined(separator: " ")
    }
    print("\n--- summary ---")
    print("elapsed: \(Int(elapsed()))s, panes: \(paneCount), csv: \(csvPath)")
    print("tracked procs: \(summary)")
    exit(0)
}
signalSource.resume()
signal(SIGINT, SIG_IGN)

guard let url = URL(string: targetURL) else {
    fputs("invalid URL: \(targetURL)\n", stderr)
    exit(2)
}
print("loading \(targetURL) x\(paneCount) (csv: \(csvPath), interval: \(interval)s)")
for (view, delegate) in zip(webViews, delegates) {
    delegate.targetURL = url
    view.load(URLRequest(url: url))
}

RunLoop.main.run()

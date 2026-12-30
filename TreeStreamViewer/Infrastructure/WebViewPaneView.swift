// WKWebView によるブラウザサーフェスの実装。

import AppKit
import Foundation
import QuartzCore
import SwiftUI
import WebKit

/// WebView へ設定するユーザーエージェント。
/// WKWebView の既定の表記には Version と Safari のトークンが無く、Google のログインで
/// 埋め込みブラウザとみなされて拒否される。エンジンと一致する Safari の表記を使う。
nonisolated public let webViewUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.2 Safari/605.1.15"

/// 広告配信ドメインへのサードパーティのサブリソース要求を遮断するルール。
/// resource-type から document と popup を外し、load-type は third-party 限定にすることで、
/// メインフレームのページ遷移やログイン遷移を遮断しない。
/// 映像・音声の配信ドメイン（googlevideo.com 等）も対象外にし、広告配信ドメインだけを対象にする。
nonisolated public enum AdBlockContentRules {
    /// コンパイル済みルールの保存識別子。ルール内容を変更したら末尾のバージョンを上げる。
    public static let identifier = "tree-stream-viewer-adblock-v1"

    /// WebKit のコンテンツルール正規表現はグループの ? 量化子を拒否するため、単純な式を列挙する。
    private static let hostPatterns = [
        #"^https?://doubleclick\.net/"#,
        #"^https?://[^/]+\.doubleclick\.net/"#,
        #"^https?://googlesyndication\.com/"#,
        #"^https?://[^/]+\.googlesyndication\.com/"#,
        #"^https?://adservice\.google\.[^/]+/"#,
        #"^https?://[^/]+\.adservice\.google\.[^/]+/"#,
    ]

    public static var encodedJSON: String {
        let entries: [[String: Any]] = hostPatterns.map { pattern in
            [
                "trigger": [
                    "url-filter": pattern,
                    "load-type": ["third-party"],
                    "resource-type": ["style-sheet", "script", "font", "media", "svg-document", "raw", "image", "other"],
                ],
                "action": ["type": "block"],
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: entries),
              let json = String(data: data, encoding: .utf8) else { return "[]" }
        return json
    }
}

/// 広告ブロック用のコンテンツルールリストを一度だけ取得・コンパイルし、各 WebView へ適用する。
/// 保存済みのコンパイル結果があれば再コンパイルせずに読み込む。コンテンツコントローラは弱参照で保持する。
@MainActor
public final class AdBlockContentRuleProvider {
    public static let shared = AdBlockContentRuleProvider()
    public private(set) var ruleList: WKContentRuleList?
    private var isLoading = false
    private var targets: [WeakControllerBox] = []

    private final class WeakControllerBox {
        weak var controller: WKUserContentController?
        init(_ controller: WKUserContentController) { self.controller = controller }
    }

    private init() {}

    public func register(controller: WKUserContentController) {
        prepare()
        targets.removeAll { $0.controller == nil }
        guard !targets.contains(where: { $0.controller === controller }) else { return }
        targets.append(WeakControllerBox(controller))
        if let ruleList {
            controller.add(ruleList)
        }
    }

    private func prepare() {
        guard ruleList == nil, !isLoading, let store = WKContentRuleListStore.default() else { return }
        isLoading = true
        store.lookUpContentRuleList(forIdentifier: AdBlockContentRules.identifier) { [weak self] existing, _ in
            if let existing {
                Task { @MainActor [weak self] in self?.finish(with: existing) }
                return
            }
            store.compileContentRuleList(
                forIdentifier: AdBlockContentRules.identifier,
                encodedContentRuleList: AdBlockContentRules.encodedJSON
            ) { [weak self] compiled, error in
                if let error { NSLog("[adblock] rule compile failed: %@", error.localizedDescription) }
                Task { @MainActor [weak self] in
                    if let compiled {
                        self?.finish(with: compiled)
                    } else {
                        self?.isLoading = false
                    }
                }
            }
        }
    }

    private func finish(with list: WKContentRuleList) {
        ruleList = list
        isLoading = false
        targets = targets.filter { box in
            guard let controller = box.controller else { return false }
            controller.add(list)
            return true
        }
    }
}

/// ページへ注入するスクリプトとミュート適用スクリプト。
nonisolated public enum WebViewScripts {
    public static let activationMessage = "__tsv_activated"
    public static let faviconMessagePrefix = "__tsv_favicon:"
    public static let themeColorMessagePrefix = "__tsv_theme_color:"
    public static let openTabMessagePrefix = "__tsv_open_tab:"
    public static let playbackStalledMessage = "__tsv_playback_stalled"
    public static let mediaGateRequestMessage = "__tsv_media_gate_request"
    public static let mediaGateDoneMessage = "__tsv_media_gate_done"

    /// 全フレームへ注入し、マウスダウンとファビコンをホストへ通知する初期化スクリプト。
    public static let uiScript = """
    (() => { if (!window.__tsvUiGuard) { window.__tsvUiGuard = true; const post = (m) => { try { if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ipc) { window.webkit.messageHandlers.ipc.postMessage(m); } } catch (e) {} }; document.addEventListener('mousedown', () => post('__tsv_activated'), true); document.addEventListener('click', (e) => { if (e.metaKey || e.button === 1) { const a = e.target && e.target.closest ? e.target.closest('a[href]') : null; if (a) { e.preventDefault(); e.stopPropagation(); post('__tsv_open_tab:' + a.href); } } }, true); const sendFavicon = () => { try { const l = document.querySelector('link[rel~="icon"]') || document.querySelector('link[rel="apple-touch-icon"]'); if (l && l.href) post('__tsv_favicon:' + l.href); } catch (e) {} }; document.addEventListener('DOMContentLoaded', sendFavicon); window.addEventListener('load', sendFavicon);     if (window.top === window) {
    let lastThemeColor;
    const toHex = (s) => {
        if (!s) return '';
        s = String(s).trim();
        if (/^#[0-9a-f]{6}$/i.test(s)) return s.toLowerCase();
        if (/^#[0-9a-f]{3}$/i.test(s)) return ('#' + s[1] + s[1] + s[2] + s[2] + s[3] + s[3]).toLowerCase();
        const m = s.match(/^rgba?\\(\\s*(\\d+)[,\\s]+(\\d+)[,\\s]+(\\d+)/i);
        if (m) return '#' + [m[1], m[2], m[3]].map(n => Math.min(255, Number(n)).toString(16).padStart(2, '0')).join('');
        return '';
    };
    const isAccentLike = (hex) => {
        const r = parseInt(hex.slice(1, 3), 16), g = parseInt(hex.slice(3, 5), 16), b = parseInt(hex.slice(5, 7), 16);
        return Math.max(r, g, b) - Math.min(r, g, b) >= 30;
    };
    const extractThemeColor = () => {
        const metas = Array.from(document.querySelectorAll('meta[name="theme-color"]'));
        const m = metas.find(el => !el.media || window.matchMedia(el.media).matches) || metas[0];
        const metaHex = m ? toHex(m.content) : '';
        if (metaHex) return metaHex;
        // meta が無いページは、ヘッダー周辺の要素から彩度のある背景色を代表色として拾う。
        const headers = Array.from(document.querySelectorAll('header, [role="banner"], .siteHeader, [class*="site-header"], [class*="Header"], .header, #header')).slice(0, 30);
        const pool = [];
        headers.forEach(el => { pool.push(el); if (el.children) pool.push(...Array.from(el.children).slice(0, 5)); });
        for (const el of pool.slice(0, 100)) {
            const hex = toHex(window.getComputedStyle(el).backgroundColor);
            if (hex && isAccentLike(hex)) return hex;
        }
        return '';
    };
    const sendThemeColor = () => {
        try {
            const value = extractThemeColor();
            if (value !== lastThemeColor) { lastThemeColor = value; post('__tsv_theme_color:' + value); }
        } catch (e) {}
    };
    let themeTimer = null;
    const scheduleThemeColor = () => {
        if (document.hidden || themeTimer !== null) return;
        themeTimer = setTimeout(() => { themeTimer = null; if (!document.hidden) sendThemeColor(); }, 100);
    };
    document.addEventListener('DOMContentLoaded', () => {
        sendThemeColor();
        if (window.MutationObserver && document.head) {
            new MutationObserver(scheduleThemeColor).observe(document.head, { childList: true, subtree: true, attributes: true, attributeFilter: ['content', 'media'] });
        }
        document.addEventListener('visibilitychange', () => { if (!document.hidden) scheduleThemeColor(); });
        setTimeout(sendThemeColor, 1000);
    });
    window.addEventListener('load', sendThemeColor);
    } } })();
    """

    /// ページ内検索を実行し、一致件数と現在の位置（1始まり）を返すスクリプト。
    /// 同じ検索語のまま呼ばれると次/前の一致へ移動する。
    /// ハイライトには CSS Custom Highlight API を使い、未対応環境では選択範囲で代用する。
    public static func findScript(query: String, backwards: Bool, reset: Bool = false) -> String {
        let encoded = (try? JSONSerialization.data(withJSONObject: [query]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let queryJSON = String(encoded.dropFirst().dropLast())
        let backwardsFlag = backwards ? "true" : "false"
        let resetFlag = reset ? "true" : "false"
        return """
        (() => {
        const query = \(queryJSON);
        const backwards = \(backwardsFlag);
        const reset = \(resetFlag);
        const clearHighlights = () => { try { if (window.CSS && CSS.highlights) { CSS.highlights.delete('tsv-find'); CSS.highlights.delete('tsv-find-current'); } } catch (e) {} };
        const clearSelectionIfOwned = () => { if (window.__tsvFindSelectionUsed) { try { const sel = window.getSelection(); if (sel) sel.removeAllRanges(); } catch (e) {} window.__tsvFindSelectionUsed = false; } };
        if (!query) { window.__tsvFind = null; clearHighlights(); clearSelectionIfOwned(); return { count: 0, index: 0 }; }
        const styleId = '__tsvFindStyle';
        if (!document.getElementById(styleId)) {
            const st = document.createElement('style');
            st.id = styleId;
            const nonce = (document.querySelector('[nonce]') || {}).nonce || '';
            if (nonce) st.nonce = nonce;
            st.textContent = '::highlight(tsv-find){background-color:rgba(255,213,79,0.45);}::highlight(tsv-find-current){background-color:#ff9800;color:#000;}';
            (document.head || document.documentElement).appendChild(st);
        }
        const ranges = [];
        const root = document.body || document.documentElement;
        if (root) {
            const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, { acceptNode: (n) => {
                const v = n.nodeValue;
                if (!v || !n.parentElement) return NodeFilter.FILTER_REJECT;
                const tag = n.parentElement.tagName;
                if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'NOSCRIPT' || tag === 'TEXTAREA') return NodeFilter.FILTER_REJECT;
                return NodeFilter.FILTER_ACCEPT;
            } });
            let escaped = '';
            for (const ch of query) { escaped += '\\\\^$.*+?()[]{}|'.includes(ch) ? '\\\\' + ch : ch; }
            const re = new RegExp(escaped, 'gi');
            let node;
            while ((node = walker.nextNode())) {
                const text = node.nodeValue;
                re.lastIndex = 0;
                let m;
                while ((m = re.exec(text)) !== null) {
                    if (!m[0].length) { re.lastIndex++; continue; }
                    const r = document.createRange();
                    r.setStart(node, m.index);
                    r.setEnd(node, m.index + m[0].length);
                    ranges.push(r);
                }
            }
        }
        const prev = reset ? null : window.__tsvFind;
        let index;
        if (prev && prev.query === query && ranges.length > 0) {
            index = (prev.index + (backwards ? -1 : 1) + ranges.length) % ranges.length;
        } else {
            index = backwards ? ranges.length - 1 : 0;
        }
        window.__tsvFind = { query, count: ranges.length, index };
        if (ranges.length > 0) {
            const current = ranges[index];
            try {
                if (window.CSS && CSS.highlights && typeof Highlight !== 'undefined') {
                    const all = new Highlight();
                    ranges.forEach((r) => all.add(r));
                    CSS.highlights.set('tsv-find', all);
                    const cur = new Highlight();
                    cur.add(current);
                    CSS.highlights.set('tsv-find-current', cur);
                    clearSelectionIfOwned();
                } else {
                    const sel = window.getSelection();
                    if (sel) { sel.removeAllRanges(); sel.addRange(current); window.__tsvFindSelectionUsed = true; }
                }
                const el = current.startContainer.parentElement;
                if (el) el.scrollIntoView({ block: 'center', inline: 'nearest' });
            } catch (e) {}
        } else {
            clearHighlights();
            clearSelectionIfOwned();
        }
        return { count: ranges.length, index: ranges.length > 0 ? index + 1 : 0 };
        })()
        """
    }

    /// ページ内検索のハイライトと状態を解除するスクリプト。
    public static let clearFindScript = """
    (() => {
    window.__tsvFind = null;
    try {
        if (window.CSS && CSS.highlights) { CSS.highlights.delete('tsv-find'); CSS.highlights.delete('tsv-find-current'); }
        if (window.__tsvFindSelectionUsed) {
            const sel = window.getSelection();
            if (sel) sel.removeAllRanges();
        }
    } catch (e) {}
    window.__tsvFindSelectionUsed = false;
    })()
    """

    /// YouTube配信の開始時刻を、現在の動画のプレーヤー応答から取得する。
    /// おすすめ欄など別動画の時刻を拾わないよう `ytInitialPlayerResponse` の範囲だけを見る。
    /// 第1候補は `liveBroadcastDetails.startTimestamp`（ISO 8601）、第2候補は待機画面の `scheduledStartTime`（epoch秒）。
    public static let scheduledStartScript = """
    (() => {
      const empty = { videoId: null, locationVideoId: null, startTimestamp: null, scheduledStartEpoch: null, isLiveNow: false, isUpcoming: false };
      let locationVideoId = null;
      try {
        const u = new URL(location.href);
        if (u.hostname === 'youtu.be') locationVideoId = u.pathname.split('/').filter(Boolean)[0] || null;
        else if (u.pathname === '/watch') locationVideoId = u.searchParams.get('v');
        else if (u.pathname.startsWith('/shorts/') || u.pathname.startsWith('/live/')) locationVideoId = u.pathname.split('/').filter(Boolean)[1] || null;
      } catch (e) {}
      let pr = window.ytInitialPlayerResponse || null;
      // SPA遷移直後は初期応答が残るため、現在の動画と一致するプレーヤーの応答があればそちらを使う。
      try {
        const player = document.getElementById('movie_player');
        const live = player && player.getPlayerResponse ? player.getPlayerResponse() : null;
        if (live && live.videoDetails && live.videoDetails.videoId && live.videoDetails.videoId === locationVideoId) pr = live;
      } catch (e) {}
      if (!pr) { empty.locationVideoId = locationVideoId; return empty; }
      const mf = pr.microformat && pr.microformat.playerMicroformatRenderer ? pr.microformat.playerMicroformatRenderer : {};
      const lbd = mf.liveBroadcastDetails || {};
      let epoch = null;
      try {
        const renderer = pr.playabilityStatus && pr.playabilityStatus.liveStreamability && pr.playabilityStatus.liveStreamability.liveStreamabilityRenderer;
        const slate = renderer && renderer.offlineSlate && renderer.offlineSlate.liveStreamOfflineSlateRenderer;
        const raw = slate ? slate.scheduledStartTime : null;
        if (raw != null && raw !== '') { const n = Number(raw); if (isFinite(n) && n > 0) epoch = n; }
      } catch (e) {}
      return {
        videoId: pr.videoDetails && pr.videoDetails.videoId ? pr.videoDetails.videoId : null,
        locationVideoId: locationVideoId,
        startTimestamp: lbd.startTimestamp || null,
        scheduledStartEpoch: epoch,
        isLiveNow: lbd.isLiveNow === true,
        isUpcoming: pr.videoDetails ? pr.videoDetails.isUpcoming === true : false
      };
    })()
    """

    /// 購読フィードからライブ配信と配信予定を取得する。
    /// 画面のHTMLやDOMには依存せず、YouTubeがページ内で使うInnerTube（`/youtubei/v1/browse`）の
    /// JSONを読み取り、`videoId` とライブ・配信予定の印を持つ要素を汎用的に探す。
    /// ログイン中のみ購読フィードを取得できるため、`SAPISID` から認証ヘッダを作る。
    /// 返り値は `{ streams: [{ videoId, title, channelName, isLive, startEpoch, startTimestamp }], error }`。
    public static let youtubeSubscriptionStreamsScript = """
    const __tsvPayload = await (async () => {
      const result = { streams: [], error: null };
      try {
        const cfg = window.ytcfg;
        if (!cfg || typeof cfg.get !== 'function') { result.error = 'unavailable'; return result; }
        const cookie = document.cookie.match(/(?:^|;\\s*)(?:SAPISID|__Secure-1PAPISID|__Secure-3PAPISID)=([^;]+)/);
        if (!cookie) { result.error = 'notSignedIn'; return result; }
        const timestamp = Math.floor(Date.now() / 1000);
        const origin = location.origin;
        const source = new TextEncoder().encode(timestamp + ' ' + decodeURIComponent(cookie[1]) + ' ' + origin);
        const digest = await crypto.subtle.digest('SHA-1', source);
        const hash = Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, '0')).join('');
        const apiKey = cfg.get('INNERTUBE_API_KEY') || '';
        const clientName = String(cfg.get('INNERTUBE_CONTEXT_CLIENT_NAME') || 1);
        const clientVersion = cfg.get('INNERTUBE_CLIENT_VERSION') || '';
        const context = cfg.get('INNERTUBE_CONTEXT') || { client: { clientName: 'WEB', clientVersion } };
        const visitorData = cfg.get('VISITOR_DATA') || '';
        const endpoint = '/youtubei/v1/browse?prettyPrint=false' + (apiKey ? '&key=' + encodeURIComponent(apiKey) : '');
        const headers = {
          'Content-Type': 'application/json',
          'X-Youtube-Client-Name': clientName,
          'X-Youtube-Client-Version': clientVersion,
          'X-Origin': origin,
          'Authorization': 'SAPISIDHASH ' + timestamp + '_' + hash,
          'X-Goog-AuthUser': String(cfg.get('SESSION_INDEX') || 0)
        };
        if (visitorData) headers['X-Goog-Visitor-Id'] = visitorData;
        const request = async (body) => {
          const response = await fetch(endpoint, {
            method: 'POST',
            credentials: 'include',
            headers,
            body: JSON.stringify(Object.assign({ context }, body))
          });
          if (!response.ok) throw new Error(response.status === 401 ? 'notSignedIn' : 'requestFailed');
          return response.json();
        };
        const textOf = (value) => {
          if (!value) return '';
          if (typeof value === 'string') return value;
          if (typeof value.content === 'string') return value.content;
          if (typeof value.simpleText === 'string') return value.simpleText;
          if (Array.isArray(value.runs)) return value.runs.map((r) => r && typeof r.text === 'string' ? r.text : '').join('');
          return '';
        };
        // badges・thumbnailOverlays・メタデータのバッジ表示など、形が異なってもライブ・予定の印を拾う。
        const badgeLabels = (root) => {
          const labels = [];
          const push = (value) => { const text = textOf(value); if (text) labels.push(text); };
          const visited = new Set();
          const scan = (node, depth) => {
            if (!node || typeof node !== 'object' || depth > 10 || visited.has(node)) return;
            visited.add(node);
            if (Array.isArray(node)) {
              for (const child of node) scan(child, depth + 1);
              return;
            }
            const timeStatus = node.thumbnailOverlayTimeStatusRenderer;
            if (timeStatus) { push(timeStatus.text); push(timeStatus.style); }
            const metadataBadge = node.metadataBadgeRenderer;
            if (metadataBadge) {
              push(metadataBadge.label);
              push(metadataBadge.style);
              if (metadataBadge.icon) push(metadataBadge.icon.iconType);
            }
            const thumbnailBadge = node.thumbnailBadgeViewModel;
            if (thumbnailBadge) { push(thumbnailBadge.text); push(thumbnailBadge.badgeStyle); }
            const badgeRenderer = node.badgeRenderer;
            if (badgeRenderer) { push(badgeRenderer.label); push(badgeRenderer.style); }
            for (const key in node) {
              const child = node[key];
              if (child && typeof child === 'object') scan(child, depth + 1);
            }
          };
          scan(root, 0);
          return labels;
        };
        const labelKinds = (labels) => {
          const text = labels.map((label) => String(label).toLowerCase()).join(' ');
          return {
            live: text.includes('live') || text.includes('ライブ'),
            upcoming: text.includes('upcoming') || text.includes('配信予定') || text.includes('予定')
          };
        };
        // 配信予定の一覧には開始時刻が構造化されておらず、メタデータの表示文字列（例: 2026/12/22 21:00 に公開予定）だけを持つ。
        const parseScheduledEpoch = (text) => {
          if (!text) return null;
          let match = text.match(/(\\d{4})\\/(\\d{1,2})\\/(\\d{1,2})\\s+(\\d{1,2}):(\\d{2})/);
          if (!match) match = text.match(/(\\d{4})年\\s*(\\d{1,2})月\\s*(\\d{1,2})日\\s*(\\d{1,2}):(\\d{2})/);
          if (match) {
            const date = new Date(Number(match[1]), Number(match[2]) - 1, Number(match[3]), Number(match[4]), Number(match[5]), 0, 0);
            const epoch = date.getTime();
            return Number.isFinite(epoch) && epoch > 0 ? Math.floor(epoch / 1000) : null;
          }
          const cleaned = text.replace(/に公開予定|に配信予定|公開予定|配信予定|Scheduled for|Premieres/gi, ' ').trim();
          const parsed = Date.parse(cleaned);
          return Number.isFinite(parsed) && parsed > 0 ? Math.floor(parsed / 1000) : null;
        };
        const metadataTexts = (node) => {
          const texts = [];
          const lockup = node.metadata && node.metadata.lockupMetadataViewModel;
          const view = lockup && lockup.metadata && lockup.metadata.contentMetadataViewModel;
          if (!view) return texts;
          for (const row of view.metadataRows || []) {
            for (const part of row.metadataParts || []) {
              const text = textOf(part && part.text);
              if (text) texts.push(text);
            }
          }
          return texts;
        };
        const videoIdOf = (node) => {
          if (typeof node.videoId === 'string' && node.videoId) return node.videoId;
          // 新しい一覧の lockupViewModel は contentId に動画IDを持つ。
          if (typeof node.contentId === 'string' && /^[A-Za-z0-9_-]{11}$/.test(node.contentId)) {
            if (node.contentType === 'LOCKUP_CONTENT_TYPE_VIDEO' ||
                node.rendererContext ||
                (node.metadata && node.metadata.lockupMetadataViewModel)) {
              return node.contentId;
            }
          }
          return '';
        };
        const titleOf = (node) => {
          const direct = textOf(node.title) || textOf(node.headline);
          if (direct) return direct;
          const lockup = node.metadata && node.metadata.lockupMetadataViewModel;
          if (lockup) {
            const title = textOf(lockup.title);
            if (title) return title;
          }
          return '';
        };
        const channelOf = (node) => {
          const direct = textOf(node.ownerText) || textOf(node.longBylineText) || textOf(node.shortBylineText);
          if (direct) return direct;
          const lockup = node.metadata && node.metadata.lockupMetadataViewModel;
          const view = lockup && lockup.metadata && lockup.metadata.contentMetadataViewModel;
          if (!view) return '';
          // メタデータ行の先頭はチャンネル名、後続は公開予定などの日時文字列。
          for (const row of view.metadataRows || []) {
            for (const part of row.metadataParts || []) {
              const text = textOf(part && part.text);
              if (text && parseScheduledEpoch(text) === null) return text;
            }
          }
          return '';
        };
        const isVideoNode = (value) => {
          return !!(value && typeof value === 'object' && !Array.isArray(value) && videoIdOf(value));
        };
        const videos = new Map();
        const collect = (root) => {
          const stack = [root];
          while (stack.length > 0) {
            const node = stack.pop();
            if (!node || typeof node !== 'object') continue;
            if (Array.isArray(node)) {
              for (const child of node) stack.push(child);
              continue;
            }
            const videoId = videoIdOf(node);
            if (videoId) {
              const labels = badgeLabels(node);
              const kinds = labelKinds(labels);
              const upcomingData = node.upcomingEventData && typeof node.upcomingEventData === 'object' ? node.upcomingEventData : null;
              const upcoming = !!upcomingData || kinds.upcoming;
              const live = !upcoming && kinds.live;
              if (live || upcoming) {
                let startEpoch = null;
                let startTimestamp = null;
                if (upcomingData) {
                  const start = upcomingData.startTime;
                  if (typeof start === 'number' && isFinite(start) && start > 0) startEpoch = start;
                  else if (typeof start === 'string' && /^[0-9]+$/.test(start)) startEpoch = Number(start);
                  if (typeof upcomingData.startTimestamp === 'string') startTimestamp = upcomingData.startTimestamp;
                }
                if (upcoming && startEpoch === null && startTimestamp === null) {
                  for (const text of metadataTexts(node)) {
                    const epoch = parseScheduledEpoch(text);
                    if (epoch !== null) { startEpoch = epoch; break; }
                  }
                }
                if (!videos.has(videoId)) {
                  videos.set(videoId, {
                    videoId,
                    title: titleOf(node) || videoId,
                    channelName: channelOf(node),
                    isLive: live,
                    startEpoch,
                    startTimestamp
                  });
                }
              }
            }
            for (const key in node) {
              const child = node[key];
              if (child && typeof child === 'object') stack.push(child);
            }
          }
        };
        const containsVideo = (value) => {
          if (!value || typeof value !== 'object') return false;
          if (isVideoNode(value)) return true;
          if (Array.isArray(value)) return value.some(containsVideo);
          for (const key in value) if (containsVideo(value[key])) return true;
          return false;
        };
        const continuationTokenOf = (value) => {
          if (!value || typeof value !== 'object') return null;
          if (typeof value.continuation === 'string' && value.continuation) return value.continuation;
          if (value.continuationCommand && typeof value.continuationCommand.token === 'string') return value.continuationCommand.token;
          if (Array.isArray(value)) {
            for (const item of value) {
              const token = continuationTokenOf(item);
              if (token) return token;
            }
            return null;
          }
          for (const key in value) {
            const token = continuationTokenOf(value[key]);
            if (token) return token;
          }
          return null;
        };
        const feedContinuation = (value) => {
          if (Array.isArray(value)) {
            if (value.some(containsVideo)) {
              for (let i = value.length - 1; i >= 0; i--) {
                const token = continuationTokenOf(value[i]);
                if (token) return token;
              }
            }
            for (const item of value) {
              const token = feedContinuation(item);
              if (token) return token;
            }
            return null;
          }
          if (value && typeof value === 'object') {
            for (const key in value) {
              const token = feedContinuation(value[key]);
              if (token) return token;
            }
          }
          return null;
        };
        const seen = new Set();
        let body = { browseId: 'FEsubscriptions' };
        for (let page = 0; page < 10; page++) {
          const data = await request(body);
          collect(data);
          const token = feedContinuation(data);
          if (!token || seen.has(token)) break;
          seen.add(token);
          body = { continuation: token };
        }
        result.streams = Array.from(videos.values());
        return result;
      } catch (error) {
        result.error = error && error.message === 'notSignedIn' ? 'notSignedIn' : 'requestFailed';
        return result;
      }
    })();
    return __tsvPayload;
    """

    /// YouTubeの高評価または低評価ボタンを1回クリックする。
    /// すでに高評価・低評価のどちらかが押されている場合は何もしない。戻り値は実際に押したかどうか。
    public static func autoRatingScript(like: Bool) -> String {
        let likeFlag = like ? "true" : "false"
        return """
        (() => {
          try {
            const likeWanted = \(likeFlag);
            const containers = Array.from(document.querySelectorAll('segmented-like-dislike-button-view-model, ytd-segmented-like-dislike-button-renderer'));
            const scope = containers.find((c) => c.querySelector('button')) || document.querySelector('ytd-watch-metadata') || document;
            const buttons = Array.from(scope.querySelectorAll('button'));
            const labelOf = (b) => String(b.getAttribute('aria-label') || b.title || '').toLowerCase();
            const isDislikeLabel = (s) => s.includes('dislike') || s.includes('低評価');
            const isLikeLabel = (s) => !isDislikeLabel(s) && (s.includes('like') || s.includes('いいね') || s.includes('高評価'));
            let likeBtn = buttons.find((b) => isLikeLabel(labelOf(b))) || null;
            let dislikeBtn = buttons.find((b) => isDislikeLabel(labelOf(b))) || null;
            if ((!likeBtn || !dislikeBtn) && containers.length > 0) {
              const groupButtons = Array.from(containers[0].querySelectorAll('button'));
              if (groupButtons.length >= 2) {
                likeBtn = likeBtn || groupButtons[0];
                dislikeBtn = dislikeBtn || groupButtons[1];
              }
            }
            const pressed = (b) => b && (b.getAttribute('aria-pressed') === 'true' || b.classList.contains('is-liked') || b.classList.contains('is-disliked'));
            if (pressed(likeBtn) || pressed(dislikeBtn)) return false;
            const target = likeWanted ? likeBtn : dislikeBtn;
            if (!target) return false;
            target.click();
            return true;
          } catch (e) { return false; }
        })()
        """
    }

    /// ページ内の video 要素へミュート状態とホバープレビュー方針を適用するスクリプト。
    /// YouTubeのメインプレーヤー（`#movie_player` 内）とショートのプレーヤー（`#shorts-player` 内）はペインのミュート中だけ強制ミュートし、解除時は元のミュート状態へ戻す。
    /// 強制ミュート中にページ側がミュートを解除した場合は、解除後の状態を新しい元の状態として記録する。
    /// YouTubeページ自身の音量・ミュート操作は上書きしない。
    /// YouTubeのプレビュー用コンテナ内の動画だけをホバー設定に従わせる。メインプレーヤーとして見た動画が一時的にプレーヤー外へ移動してもホバー扱いにはせず、どちらとも判定できない動画はペインのミュート中だけミュートする。
    /// YouTube以外のサイトでは従来どおり最大の video 要素だけをペインのミュート状態に従わせる（音量は変更しない）。
    /// 画面切り替えでペインが非表示になったとき、再生中のホバープレビューだけを停止するスクリプト。
    /// メインプレーヤーの再生状態やミュート設定、ホバー許可の設定には触れない。
    public static let stopHoverPreviewScript = """
    (() => {
      const selector = '#preview-container, ytd-video-preview, #inline-preview-player';
      document.querySelectorAll(selector).forEach((c) => {
        c.querySelectorAll('video').forEach((v) => { try { if (!v.paused) v.pause(); } catch (e) {} });
      });
      document.querySelectorAll('#thumbnail video').forEach((v) => { try { if (!v.paused) v.pause(); } catch (e) {} });
    })();
    """

    public static func mediaPolicyScript(paneMuted: Bool, hoverVideo: Bool, hoverAudio: Bool) -> String {
        let mutedFlag = paneMuted ? "true" : "false"
        let hoverVideoFlag = hoverVideo ? "true" : "false"
        let hoverAudioFlag = hoverAudio ? "true" : "false"
        return """
        { window.__tsvMediaPolicy = { paneMuted: \(mutedFlag), hoverVideo: \(hoverVideoFlag), hoverAudio: \(hoverAudioFlag) };
        const isYouTube = /(^|\\.)youtube\\.|youtu\\.be/.test(location.hostname);
        const playerSelector = '#movie_player, #shorts-player';
        const previewSelector = '#preview-container, ytd-video-preview, #inline-preview-player';
        const forcedMuted = window.__tsvForcedMuted || (window.__tsvForcedMuted = new WeakMap());
        const scriptMuted = window.__tsvScriptMuted || (window.__tsvScriptMuted = new WeakSet());
        const mainVideos = window.__tsvMainVideos || (window.__tsvMainVideos = new WeakSet());
        const forceMuted = (v, mute) => { if (mute) { if (!forcedMuted.has(v)) forcedMuted.set(v, v.muted); else if (!v.muted) forcedMuted.set(v, false); if (!v.muted) v.muted = true; } else if (forcedMuted.has(v)) { const previous = forcedMuted.get(v); forcedMuted.delete(v); if (v.muted !== previous) v.muted = previous; } };
        const muteByScript = (v) => { if (!v.muted) { v.muted = true; scriptMuted.add(v); } };
        const releaseScriptMute = (v) => { if (scriptMuted.has(v)) { scriptMuted.delete(v); if (v.muted) v.muted = false; } };
        const applyMain = (v) => { const p = window.__tsvMediaPolicy; if (scriptMuted.has(v)) { scriptMuted.delete(v); if (p.paneMuted) { if (!forcedMuted.has(v)) forcedMuted.set(v, false); } else if (v.muted) { v.muted = false; } } forceMuted(v, p.paneMuted); };
        const applyOne = (v) => { try { const p = window.__tsvMediaPolicy; const inPlayer = v.closest && v.closest(playerSelector); if (inPlayer) mainVideos.add(v); if (inPlayer || mainVideos.has(v)) { applyMain(v); return; } if (!v.closest || !v.closest(previewSelector)) { if (p.paneMuted) muteByScript(v); else releaseScriptMute(v); return; } if (!p.hoverVideo) { muteByScript(v); if (!v.paused) v.pause(); return; } const target = p.paneMuted || !p.hoverAudio; if (target) { muteByScript(v); } else { releaseScriptMute(v); } } catch (e) {} };
        const applyAll = () => { const p = window.__tsvMediaPolicy; const videos = Array.from(document.querySelectorAll('video')); if (!isYouTube) { if (!videos.length) return; const area = (v) => v.clientWidth * v.clientHeight; const main = videos.reduce((a, b) => area(b) > area(a) ? b : a); videos.forEach((v) => { try { const targetMuted = v === main && area(v) > 0 ? p.paneMuted : true; if (v.muted !== targetMuted) v.muted = targetMuted; } catch (e) {} }); return; } videos.forEach(applyOne); let st = document.getElementById('__tsvHoverCss'); const hn = (document.querySelector('[nonce]') || {}).nonce || ''; if (st && hn && st.nonce !== hn) { st.remove(); st = null; } if (!p.hoverVideo && !st) { const el = document.createElement('style'); el.id = '__tsvHoverCss'; if (hn) el.nonce = hn; el.textContent = '#preview-container{display:none!important}#thumbnail video{display:none!important}'; (document.head || document.documentElement).appendChild(el); } else if (p.hoverVideo && st) { st.remove(); } };
        window.__tsvMediaPolicyAPI = { applyAll, applyOne };
        applyAll();
        if (!window.__tsvMediaGuard) { window.__tsvMediaGuard = true; let mediaScheduled = { value: false }; const addedHasVideo = (m) => { const list = m.addedNodes; for (let i = 0; i < list.length; i++) { const n = list[i]; if (n.nodeName === 'VIDEO' || (n.querySelector && n.querySelector('video'))) return true; } return false; }; new MutationObserver((mutations) => { if (mediaScheduled.value || document.hidden) return; let hasVideo = false; for (let i = 0; i < mutations.length; i++) { if (addedHasVideo(mutations[i])) { hasVideo = true; break; } } if (!hasVideo) return; mediaScheduled.value = true; setTimeout(() => { mediaScheduled.value = false; if (!document.hidden) applyAll(); }, 50); }).observe(document.documentElement, { childList: true, subtree: true }); document.addEventListener('visibilitychange', () => { if (!document.hidden) applyAll(); }); const handleMediaEvent = (e) => { if (!(e.target instanceof HTMLVideoElement)) return; if (isYouTube) applyOne(e.target); else applyAll(); }; ['play', 'playing', 'volumechange'].forEach((name) => document.addEventListener(name, handleMediaEvent, true)); const blockHover = (e) => { if (!window.__tsvMediaPolicy.hoverVideo && e.target.closest && e.target.closest('#thumbnail')) e.stopPropagation(); }; document.addEventListener('mouseover', blockHover, true); document.addEventListener('mouseenter', blockHover, true); setInterval(() => { if (!document.hidden) applyAll(); }, 2000); } }
        """
    }
    /// 長時間再生の停滞を検知してホストへ通知し、リロードで回復させるスクリプト。
    /// 再生中のはずのメイン動画の再生位置が60秒間進まない場合に通知する。
    /// メディアバッファ（MediaSource / SourceBuffer）は直接操作しない。
    /// ライブ配信の音声バッファを外部から削除すると映像は継続しても音声だけが途切れることがあるため。
    public static let playbackMaintenanceScript = """
    (() => {
      if (window.__tsvPlaybackMaintenanceGuard) return;
      window.__tsvPlaybackMaintenanceGuard = true;
      const STALL_LIMIT_MS = 60000;
      const RELOAD_COOLDOWN_MS = 600000;
      const LAST_RELOAD_KEY = '__tsvLastStallReloadAt';
      let lastReloadAt = 0;
      let stallMs = 0;
      let lastVideo = null;
      let lastTime = null;

      const postStalled = () => {
        try {
          const now = Date.now();
          let prev = lastReloadAt;
          try { prev = Math.max(prev, Number(sessionStorage.getItem(LAST_RELOAD_KEY) || 0)); } catch (e) {}
          if (now - prev < RELOAD_COOLDOWN_MS) return false;
          lastReloadAt = now;
          try { sessionStorage.setItem(LAST_RELOAD_KEY, String(now)); } catch (e) {}
        } catch (e) { return false; }
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ipc) {
            window.webkit.messageHandlers.ipc.postMessage('\(playbackStalledMessage)');
            return true;
          }
        } catch (e) {}
        return false;
      };

      const pickMainVideo = (videos) => {
        const yt = document.querySelector && document.querySelector('#movie_player video');
        if (yt) return yt;
        let best = null;
        let area = 0;
        for (const v of videos) {
          if (v.closest && v.closest('#preview-container, ytd-video-preview, #inline-preview-player')) continue;
          const a = (v.clientWidth || 0) * (v.clientHeight || 0);
          if (!best || a > area) { best = v; area = a; }
        }
        return best;
      };

      const checkStall = () => {
        try {
          if (document.hidden) return;
          const v = pickMainVideo(Array.from(document.querySelectorAll('video')));
          if (!v || v.paused || v.ended || v.seeking || !v.currentSrc) {
            stallMs = 0;
            lastVideo = v;
            lastTime = v ? v.currentTime : null;
            return;
          }
          const t = v.currentTime;
          const progressed = lastVideo === v && lastTime !== null && Math.abs(t - lastTime) >= 0.05;
          lastVideo = v;
          lastTime = t;
          if (progressed || t < 0) { stallMs = 0; return; }
          stallMs += 5000;
          if (stallMs >= STALL_LIMIT_MS) { stallMs = 0; postStalled(); }
        } catch (e) {}
      };

      setInterval(checkStall, 5000);
    })();
    """

    /// メディア初期化（最初のバッファ追加）だけをホストの許可制にするスクリプト。
    /// 複数ペインの初期化が同時に行われるとWebKit内部で固まることがあるため、最初の追加を保留し、
    /// ホストが許可を出してから再開する。許可後の追加はそのまま通し、追加完了で完了を通知する。
    /// ホストからの許可が届かない場合に備え、一定時間後に自動で許可して再生を止めない。
    public static let mediaGateScript = """
    (() => {
      if (window.__tsvMediaGateGuard) return;
      const bufferPrototypes = [window.SourceBuffer, window.ManagedSourceBuffer]
        .filter((c) => c && c.prototype && typeof c.prototype.appendBuffer === 'function')
        .map((c) => c.prototype);
      if (bufferPrototypes.length === 0) return;
      window.__tsvMediaGateGuard = true;
      const post = (m) => { try { if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ipc) { window.webkit.messageHandlers.ipc.postMessage(m); } } catch (e) {} };
      const originalAppends = new Map(bufferPrototypes.map((p) => [p, p.appendBuffer]));
      const pending = [];
      let granted = false;
      let requested = false;
      window.__tsvGrantMediaAppend = () => {
        if (granted) return;
        granted = true;
        for (const item of pending.splice(0)) {
          try { item.original.call(item.buffer, item.data); } catch (e) {}
        }
      };
      for (const prototype of bufferPrototypes) {
        prototype.appendBuffer = function (data) {
          if (granted) return originalAppends.get(Object.getPrototypeOf(this)).call(this, data);
          pending.push({ buffer: this, data, original: originalAppends.get(Object.getPrototypeOf(this)) });
          // 初期化の追加が終わった時点で完了通知を送り、ロック保持を最短にする。
          if (!this.__tsvGateWatching) {
            this.__tsvGateWatching = true;
            this.addEventListener('updateend', () => { if (granted) post('\(mediaGateDoneMessage)'); });
          }
          if (!requested) {
            requested = true;
            post('\(mediaGateRequestMessage)');
            // ホストからの許可が失われた場合の保険。順番待ちの最長想定より十分長くし、順序を壊さない。
            setTimeout(() => window.__tsvGrantMediaAppend(), 45000);
          }
          return undefined;
        };
      }
      document.addEventListener('loadeddata', () => { if (granted) post('\(mediaGateDoneMessage)'); }, true);
    })()
    """

    /// 非表示ペインのメイン動画を一時停止し、再表示時にここで停止したものだけを再開するスクリプト。
    /// ユーザー自身が停止していた動画やホバープレビューの状態には触れない。
    public static func playbackSuspensionScript(suspended: Bool) -> String {
        let suspendedFlag = suspended ? "true" : "false"
        return """
        (() => {
          const suspended = \(suspendedFlag);
          const previewSelector = '#preview-container, ytd-video-preview, #inline-preview-player';
          if (!window.__tsvSuspendedVideos) window.__tsvSuspendedVideos = new Set();
          const set = window.__tsvSuspendedVideos;
          const videos = Array.from(document.querySelectorAll('video'));
          if (suspended) {
            for (const v of videos) {
              try {
                if (v.closest && v.closest(previewSelector)) continue;
                if (!v.paused && !v.ended) { set.add(v); v.pause(); }
              } catch (e) {}
            }
          } else {
            const targets = Array.from(set);
            set.clear();
            for (const v of targets) {
              try { if (v.paused && !v.ended) { const p = v.play(); if (p && p.catch) p.catch(() => {}); } } catch (e) {}
            }
          }
        })()
        """
    }

    /// 非アクティブなタイルで動画プレーヤー外の CSS アニメーションだけを止めるスクリプト。
    /// 要素や iframe の表示状態（display:none 等）は変えず、切り替えによる再読み込みを防ぐ。
    public static func tileAnimationPauseScript(paused: Bool) -> String {
        let pausedFlag = paused ? "true" : "false"
        return """
        (() => {
          const paused = \(pausedFlag);
          const id = '__tsvInactiveTileStyle';
          let el = document.getElementById(id);
          if (!paused) { if (el) el.remove(); return; }
          if (!el) {
            el = document.createElement('style');
            el.id = id;
            const nonce = (document.querySelector('[nonce]') || {}).nonce || '';
            if (nonce) el.nonce = nonce;
            (document.head || document.documentElement).appendChild(el);
          }
          const css = '.animated-rolling-number-wiz *, ytd-live-chat-frame *, #chat-container * { animation-play-state: paused !important; }';
          if (el.textContent !== css) el.textContent = css;
        })()
        """
    }

    /// ユーザーCSSを適用するスクリプト。正規表現に一致する有効なエントリだけを style 要素として差し込む。
    /// SPA遷移時はURLの変化を監視して付け外しを追従する。
    public static func userCSSScript(styles: [UserCSSStyle]) -> String {
        let entries: [[String: Any]] = styles.map { style in
            [
                "id": style.id.uuidString,
                "regex": style.urlRegex,
                "css": style.css,
                "enabled": style.enabled,
            ]
        }
        let json = (try? JSONSerialization.data(withJSONObject: entries))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return """
        { window.__tsvUserCSSStyles = \(json);
        window.__tsvUserCSSStylesKey = JSON.stringify(window.__tsvUserCSSStyles);
        const applyUserCSS = () => { try {
            const seen = new Set();
            const nonce = (document.querySelector('[nonce]') || {}).nonce || '';
            for (const s of window.__tsvUserCSSStyles) {
                if (!s.enabled) continue;
                let re; try { re = new RegExp(s.regex); } catch (e) { continue; }
                if (!re.test(location.href)) continue;
                seen.add(s.id);
                let el = document.querySelector('style[data-tsv-usercss="' + s.id + '"]');
                if (el && nonce && el.nonce !== nonce) { el.remove(); el = null; }
                if (!el) { el = document.createElement('style'); el.setAttribute('data-tsv-usercss', s.id); if (nonce) el.nonce = nonce; (document.head || document.documentElement).appendChild(el); }
                if (el.textContent !== s.css) el.textContent = s.css;
            }
            document.querySelectorAll('style[data-tsv-usercss]').forEach((el) => { if (!seen.has(el.getAttribute('data-tsv-usercss'))) el.remove(); });
            window.__tsvUserCSSKey = location.href + '|' + nonce + '|' + JSON.stringify(window.__tsvUserCSSStyles);
        } catch (e) {} };
        applyUserCSS();
        if (!window.__tsvUserCSSGuard) { window.__tsvUserCSSGuard = true; document.addEventListener('DOMContentLoaded', applyUserCSS); setInterval(() => { if (document.hidden) return; const nonce = (document.querySelector('[nonce]') || {}).nonce || ''; const key = location.href + '|' + nonce + '|' + window.__tsvUserCSSStylesKey; if (key !== window.__tsvUserCSSKey) applyUserCSS(); }, 1000); } }
        """
    }
}

/// SwiftUI のレイアウトへサイズを渡さない WebView コンテナ。
private final class WebViewContainer: NSView {
    var passThroughHits = false
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { .zero }
    override func hitTest(_ point: NSPoint) -> NSView? {
        if passThroughHits { return nil }
        guard let superview else { return nil }
        let localPoint = convert(point, from: superview)
        guard let webView = subviews.first, webView.frame.contains(localPoint) else { return nil }
        return super.hitTest(point)
    }
}

/// WebView の表示位置と状態。SwiftUI のモディファイアではなく NSView 側へ適用する。
public struct WebViewPlacement: Equatable {
    public let frame: CGRect
    public let isVisible: Bool
    public let isActive: Bool
    /// カード表示用の角丸（0 は角丸なし）。
    public let cornerRadius: CGFloat
    public init(frame: CGRect, isVisible: Bool, isActive: Bool, cornerRadius: CGFloat = 0) {
        self.frame = frame
        self.isVisible = isVisible
        self.isActive = isActive
        self.cornerRadius = cornerRadius
    }
}

/// WKWebView を SwiftUI から使う表現。ビューはペインごとに1つだけ生成し、再利用する。
public struct WebViewPaneView: NSViewRepresentable {
    @ObservedObject public var pane: TabPane
    public var placement: WebViewPlacement

    public init(pane: TabPane, placement: WebViewPlacement) {
        self.pane = pane
        self.placement = placement
    }

    public final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        weak var pane: TabPane?
        private var titleObservation: NSKeyValueObservation?
        /// 直前の表示状態。表示から非表示への切り替え時にホバープレビューを止めるために使う。
        var previousVisibility: Bool?
        /// 直前に非アクティブタイルのアニメーション停止を適用したか。差分適用で評価回数を抑える。
        var previousInactiveTilePaused: Bool?
        /// 自動リロードの暴走を防ぐための時刻記録（メインスレッド上でのみアクセス）。
        private var lastStallReloadAt: Date?
        private var processTerminationReloadDates: [Date] = []
        /// WebView のコンテナ。ホスト側の監視で WebView を作り直すときに差し替え先として使う。
        weak var containerView: NSView?
        /// ホスト側監視の世代番号。WebView を作り直すと旧監視を無効にする。
        private var watchdogGeneration = 0
        /// 応答のないホスト側プローブが連続した回数（メインスレッド上でのみアクセス）。
        private var unresponsiveProbeCount = 0
        /// WebView の作り直しの時刻記録（メインスレッド上でのみアクセス）。
        private var recreationDates: [Date] = []

        /// ホスト側プローブの間隔。ページ側スクリプトはメインスレッドが固まると動けないため、ホストから応答を確かめる。
        private static let watchdogProbeInterval: TimeInterval = 15
        /// プローブがこの時間内に応答しなければメインスレッドがブロックされたとみなす。
        private static let watchdogProbeTimeout: TimeInterval = 5
        /// この回数連続で応答がなければ WebView を作り直す。
        private static let watchdogUnresponsiveLimit = 2

        /// プローブの応答を一度だけ通知するための箱。
        private final class ProbeBox: @unchecked Sendable {
            private let lock = NSLock()
            private var isResolved = false
            /// 未解決なら解決済みにして true、既に解決済みなら false。
            func resolve() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if isResolved { return false }
                isResolved = true
                return true
            }
        }

        init(pane: TabPane) {
            self.pane = pane
        }

        func attach(webView: WKWebView) {
            titleObservation = webView.observe(\.title, options: [.new]) { [weak self] _, change in
                guard let title = change.newValue ?? nil, !title.isEmpty else { return }
                Task { @MainActor [weak self] in
                    self?.pane?.updateTitle(title)
                }
            }
            AdBlockContentRuleProvider.shared.register(controller: webView.configuration.userContentController)
            scheduleWatchdogProbe(webView: webView)
        }

        /// 設定済みの WebView を新規作成する（作り直し時も同じ構成で作り直すため共通化する）。
        func createWebView() -> WKWebView {
            let controller = WKUserContentController()
            controller.add(self, name: "ipc")

            let configuration = WKWebViewConfiguration()
            configuration.userContentController = controller
            // Fullscreen API（要素の全画面化）を有効にする。既定は NO のため、
            // これが無いと YouTube 等が「全画面表示はできません」と判定する。
            let preferences = WKPreferences()
            preferences.isElementFullscreenEnabled = true
            configuration.preferences = preferences
            // ピクチャーインピクチャーを許可する（全画面表示の前提条件）。
            // macOS SDK では直接プロパティが公開されていないため、存在する場合のみ設定する。
            if configuration.responds(to: NSSelectorFromString("setAllowsPictureInPictureMediaPlayback:")) {
                configuration.setValue(true, forKey: "allowsPictureInPictureMediaPlayback")
            }
            // 全ペインで単一の永続プロファイル（既定の共有データストア）を共有し、ログイン状態を共有する。
            configuration.websiteDataStore = WKWebsiteDataStore.default()

            let webView = WKWebView(frame: .zero, configuration: configuration)
            webView.customUserAgent = webViewUserAgent
            webView.navigationDelegate = self
            webView.uiDelegate = self
            #if DEBUG
            webView.isInspectable = true
            #endif
            attach(webView: webView)
            attachFullscreenObservation(webView: webView)
            return webView
        }

        /// 初期読み込みを即座に開始する。読み込みは全ペインで並行し、メディア初期化だけがゲートで直列化される。
        func loadInitial(webView: WKWebView, fallbackURLString: String?) {
            guard let pane else { return }
            let target = pane.pendingNavigationURL ?? fallbackURLString ?? pane.initialURL
            pane.pendingNavigationURL = nil
            if let url = URL(string: target) {
                webView.load(URLRequest(url: url))
            }
        }

        // MARK: - ホスト側監視（メインスレッド固着の検知と作り直し）

        /// ホスト側プローブを予約する。ページ側の監視はメインスレッドが固まると動けないため、
        /// ホストから定期的にスクリプトの応答を確かめ、連続して応答がなければ WebView を作り直す。
        private func scheduleWatchdogProbe(webView: WKWebView) {
            watchdogGeneration += 1
            let generation = watchdogGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.watchdogProbeInterval) { [weak self, weak webView] in
                guard let self, let webView, watchdogGeneration == generation, pane?.webView === webView else { return }
                guard webView.url != nil else {
                    scheduleWatchdogProbe(webView: webView)
                    return
                }
                probeResponsive(webView: webView) { [weak self] responsive in
                    guard let self, watchdogGeneration == generation, pane?.webView === webView else { return }
                    if responsive {
                        unresponsiveProbeCount = 0
                    } else {
                        unresponsiveProbeCount += 1
                        NSLog("[webview] host probe unresponsive %d/%d", unresponsiveProbeCount, Self.watchdogUnresponsiveLimit)
                        if unresponsiveProbeCount >= Self.watchdogUnresponsiveLimit {
                            unresponsiveProbeCount = 0
                            recreateWebView(oldWebView: webView)
                            // 作り替えられた場合は attach 側で次世代の監視が予約される。
                            guard pane?.webView === webView else { return }
                        }
                    }
                    scheduleWatchdogProbe(webView: webView)
                }
            }
        }

        /// 簡単なスクリプトを評価し、制限時間内に応答が返るか確かめる。
        private func probeResponsive(webView: WKWebView, completion: @escaping (Bool) -> Void) {
            let box = ProbeBox()
            webView.evaluateJavaScript("1") { _, error in
                // エラー応答は実質未応答として扱い、コンテキスト喪失を見逃さない。
                if box.resolve() { completion(error == nil) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.watchdogProbeTimeout) {
                if box.resolve() { completion(false) }
            }
        }

        /// 応答のない WebView を破棄して新しい WebView へ作り替える。
        /// 固まったプロセスはページ内からのリロードでは回復できないため、ビュー自体を作り直す。
        /// 短時間の繰り返しは制限し、連続で作り直すときはログだけ残して停止する。
        private func recreateWebView(oldWebView: WKWebView) {
            guard let pane, let containerView, pane.webView === oldWebView else { return }
            let now = Date()
            recreationDates = recreationDates.filter { now.timeIntervalSince($0) < 600 }
            guard recreationDates.count < 2 else {
                NSLog("[webview] host probe unresponsive repeatedly; skip recreation")
                return
            }
            recreationDates.append(now)
            NSLog("[webview] host probe unresponsive; recreating web view")
            let targetURLString = oldWebView.url?.absoluteString ?? pane.currentURL
            PaneLoadGate.shared.cancel(id: pane.id)
            let newWebView = createWebView()
            newWebView.wantsLayer = true
            newWebView.frame = oldWebView.frame
            newWebView.alphaValue = oldWebView.alphaValue
            newWebView.isHidden = oldWebView.isHidden
            pane.attach(webView: newWebView)
            oldWebView.stopLoading()
            oldWebView.removeFromSuperview()
            containerView.addSubview(newWebView)
            loadInitial(webView: newWebView, fallbackURLString: targetURLString)
        }

        // MARK: - WKScriptMessageHandler

        public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let pane, let body = message.body as? String else { return }
            if body == WebViewScripts.activationMessage {
                pane.onActivate?()
            } else if body.hasPrefix(WebViewScripts.faviconMessagePrefix) {
                let url = String(body.dropFirst(WebViewScripts.faviconMessagePrefix.count))
                if url.hasPrefix("https://") { pane.updateFaviconURL(url) }
            } else if body.hasPrefix(WebViewScripts.themeColorMessagePrefix) {
                let value = String(body.dropFirst(WebViewScripts.themeColorMessagePrefix.count))
                pane.updateThemeColorHex(value.isEmpty ? nil : value)
            } else if body == WebViewScripts.playbackStalledMessage {
                // サブフレーム（広告・外部iframe）からの偽装リロード要求を拒否し、ネイティブ側でも10分のクールダウンを強制する。
                guard message.frameInfo.isMainFrame else { return }
                let now = Date()
                if let last = lastStallReloadAt, now.timeIntervalSince(last) < 600 { return }
                lastStallReloadAt = now
                pane.reload()
            } else if body == WebViewScripts.mediaGateRequestMessage {
                // メインフレームからの初期化許可要求だけを受け付け、順番が来たらページへ許可を返す。
                guard message.frameInfo.isMainFrame else { return }
                PaneLoadGate.shared.request(id: pane.id) { [weak pane] in
                    pane?.grantMediaAppend()
                }
            } else if body == WebViewScripts.mediaGateDoneMessage {
                guard message.frameInfo.isMainFrame else { return }
                PaneLoadGate.shared.finish(id: pane.id)
            } else if body.hasPrefix(WebViewScripts.openTabMessagePrefix) {
                let url = String(body.dropFirst(WebViewScripts.openTabMessagePrefix.count))
                if isAllowedNavigation(url) { pane.onNewTabRequested?(url) }
            }
        }

        // MARK: - WKUIDelegate (fullscreen)

        /// フルスクリーン状態を WebView 側へ通知する。
        /// macOS 13 以降は fullscreenState で自動処理されるが、
        /// YouTube は旧来の webViewDidEnterFullScreen 等の有無で全画面可否を判定するため併せて実装する。
        public var showingFullScreen: Bool { pane?.isInFullscreen ?? false }

        public func webViewDidEnterFullscreen(_ webView: WKWebView) {
            pane?.isInFullscreen = true
        }

        public func webViewDidExitFullscreen(_ webView: WKWebView) {
            pane?.isInFullscreen = false
        }

        /// 全画面化する。ウィンドウ全体をフルスクリーンにする。
        public func enterFullScreen(_ webView: WKWebView) {
            pane?.isInFullscreen = true
            guard let window = webView.window else { return }
            if !window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
        }

        /// 全画面を終了する。
        public func exitFullScreen(_ webView: WKWebView) {
            pane?.isInFullscreen = false
            guard let window = webView.window, window.styleMask.contains(.fullScreen) else { return }
            window.toggleFullScreen(nil)
        }

        /// フルスクリーン状態の変化（新しい形式）を監視する。
        private var fullscreenObservation: NSKeyValueObservation?

        func attachFullscreenObservation(webView: WKWebView) {
            fullscreenObservation = webView.observe(\.fullscreenState, options: [.new]) { [weak self] _, change in
                guard let state = change.newValue else { return }
                DispatchQueue.main.async { [weak self] in
                    switch state {
                    case .inFullscreen: self?.pane?.isInFullscreen = true
                    case .notInFullscreen: self?.pane?.isInFullscreen = false
                    case .enteringFullscreen, .exitingFullscreen: break
                    @unknown default: break
                    }
                }
            }
        }

        // MARK: - WKNavigationDelegate

        public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            // 新規ウィンドウ要求（target=_blank 等）は新しいタブとして開く。
            if navigationAction.targetFrame == nil {
                let urlString = url.absoluteString
                if isAllowedNavigation(urlString) {
                    pane?.onNewTabRequested?(urlString)
                    decisionHandler(.cancel)
                    return
                }
            }
            if isAllowedNavigation(url.absoluteString) {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        public func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                            decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
            // ダウンロードは開始しない。表示できないコンテンツはキャンセルする。
            decisionHandler(.allow)
        }

        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            unresponsiveProbeCount = 0
            if let url = webView.url {
                pane?.updateCurrentURL(url.absoluteString)
            }
            pane?.applyMutedOnLoad()
            if previousInactiveTilePaused == true {
                pane?.applyInactiveTileAnimationPause(true)
            }
        }

        public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            if let url = webView.url {
                pane?.updateCurrentURL(url.absoluteString)
            }
            // 画像やテキストなどスクリプトが走らない新規ドキュメントへ遷移した場合に、
            // 前のページのテーマカラーが残り続けないようクリアする。
            pane?.updateThemeColorHex(nil)
        }

        public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            NSLog("[webview] failed: %@", error.localizedDescription)
        }

        public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            NSLog("[webview] failed provisional: %@", error.localizedDescription)
        }

        /// メモリ圧迫やクラッシュで WebContent プロセスが終了したとき、そのまま無音・再生不可のままにせず再読込する。
        public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            let now = Date()
            processTerminationReloadDates = processTerminationReloadDates.filter { now.timeIntervalSince($0) < 300 }
            // クラッシュを繰り返すページで無限に再読込しないよう、5分間に最大2回までとする。
            guard processTerminationReloadDates.count < 2 else {
                NSLog("[webview] web content process terminated repeatedly; skip auto reload")
                return
            }
            processTerminationReloadDates.append(now)
            NSLog("[webview] web content process terminated; reloading")
            if webView.url != nil {
                webView.reload()
            } else if let pane {
                pane.navigate(to: pane.currentURL)
            }
        }

        // MARK: - WKUIDelegate

        public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                            for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = navigationAction.request.url, isAllowedNavigation(url.absoluteString) {
                pane?.onNewTabRequested?(url.absoluteString)
            }
            return nil
        }
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(pane: pane)
    }

    public func makeNSView(context: Context) -> NSView {
        let container = WebViewContainer(frame: .zero)
        let webView: WKWebView
        if let existing = pane.webView {
            webView = existing
        } else {
            webView = makeWebView(context: context)
        }
        webView.wantsLayer = true
        webView.removeFromSuperview()
        container.addSubview(webView)
        context.coordinator.containerView = container
        return container
    }

    private func makeWebView(context: Context) -> WKWebView {
        let webView = context.coordinator.createWebView()
        pane.attach(webView: webView)
        // 初期読み込みは即座に開始する。メディア初期化だけがゲートで直列化される。
        context.coordinator.loadInitial(webView: webView, fallbackURLString: nil)
        return webView
    }

    public func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.pane = pane
        guard let container = view as? WebViewContainer, let webView = pane.webView else { return }
        // 位置・表示・ヒット判定は SwiftUI のモディファイアではなく NSView 側で適用する。
        // 状態に応じてモディファイアを変えると NSView が付け外しされ、ページが再描画される。
        if webView.frame != placement.frame { webView.frame = placement.frame }
        // カード表示のため角を丸める。全画面中は角丸を外す。
        if !webView.wantsLayer { webView.wantsLayer = true }
        let cornerRadius: CGFloat = pane.isInFullscreen ? 0 : placement.cornerRadius
        if webView.layer?.cornerCurve != .continuous { webView.layer?.cornerCurve = .continuous }
        if webView.layer?.cornerRadius != cornerRadius { webView.layer?.cornerRadius = cornerRadius }
        let masksToBounds = cornerRadius > 0
        if webView.layer?.masksToBounds != masksToBounds { webView.layer?.masksToBounds = masksToBounds }
        let targetAlpha: CGFloat = placement.isVisible ? 1 : 0
        // 非表示は alpha だけでなく isHidden にも反映し、WebKit 側でページを非表示扱いにして描画とタイマーを止める。
        // フレームは直前にタイル本来の位置へ更新済みのため、再表示時に全画面で一瞬描画されることはない。
        // アニメーションを無効にして透明度と隠蔽を同じトランザクションで切り替え、フェードによるフラッシュを防ぐ。
        if webView.alphaValue != targetAlpha || webView.isHidden == placement.isVisible {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                webView.alphaValue = targetAlpha
                webView.isHidden = !placement.isVisible
            }, completionHandler: nil)
            CATransaction.commit()
        }
        // 画面から隠れたときは、ホバープレビューに加えてメイン動画も一時停止してデコードと通信を止める。
        if context.coordinator.previousVisibility != placement.isVisible {
            if placement.isVisible {
                pane.setPlaybackSuspended(false)
            } else {
                pane.stopHoverPreview()
                pane.setPlaybackSuspended(true)
            }
        }
        context.coordinator.previousVisibility = placement.isVisible
        let inactiveTilePaused = placement.isVisible && !placement.isActive
        if context.coordinator.previousInactiveTilePaused != inactiveTilePaused {
            if inactiveTilePaused || context.coordinator.previousInactiveTilePaused != nil {
                pane.applyInactiveTileAnimationPause(inactiveTilePaused)
            }
            context.coordinator.previousInactiveTilePaused = inactiveTilePaused
        }
        webView.setAccessibilityHidden(!placement.isVisible)
        container.passThroughHits = !placement.isVisible
        // ナビゲーション保留があれば適用する（make 後に navigate が呼ばれた場合）。
        if let pending = pane.pendingNavigationURL {
            pane.pendingNavigationURL = nil
            if let url = URL(string: pending) {
                webView.load(URLRequest(url: url))
            }
        }
        if placement.isActive, let window = webView.window, window.firstResponder !== webView,
           !(window.firstResponder is NSTextView) {
            // アクティブ化時にフォーカスを引き継ぐ。クリック直後は既にフォーカス済みのため安全。
            // タイトルやテーマ色の更新などで updateNSView が繰り返し呼ばれても、フォーカス済みなら積まない。
            DispatchQueue.main.async {
                if !webView.isHidden, let window = webView.window, window.firstResponder !== webView {
                    // アドレスバー入力中は奪わないため、ファーストレスポンダがテキスト系の場合は避ける。
                    if !(window.firstResponder is NSTextView) {
                        window.makeFirstResponder(webView)
                    }
                }
            }
        }
    }
}
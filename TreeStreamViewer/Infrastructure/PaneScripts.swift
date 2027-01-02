// ペインへ注入するスクリプト。エンジン（Blink）へはドキュメント開始時に注入する。

import Foundation

/// 広告配信ドメインへのサードパーティのサブリソース要求を遮断するホストパターン。
/// メインフレームのページ遷移やログイン遷移を遮断しないよう、サブリソース要求に限って適用する。
/// 映像・音声の配信ドメイン（googlevideo.com 等）は対象外にする。
nonisolated public enum AdBlockRules {
    /// 遮断対象ホストの正規表現（URL全体に対して評価する）。
    public static let urlPatterns = [
        #"^https?://doubleclick\.net/"#,
        #"^https?://[^/]+\.doubleclick\.net/"#,
        #"^https?://googlesyndication\.com/"#,
        #"^https?://[^/]+\.googlesyndication\.com/"#,
        #"^https?://adservice\.google\.[^/]+/"#,
        #"^https?://[^/]+\.adservice\.google\.[^/]+/"#,
    ]
}

/// ページへ注入するスクリプトとミュート適用スクリプト。
nonisolated public enum PaneScripts {
    public static let activationMessage = "__tsv_activated"
    public static let faviconMessagePrefix = "__tsv_favicon:"
    public static let themeColorMessagePrefix = "__tsv_theme_color:"
    public static let openTabMessagePrefix = "__tsv_open_tab:"
    public static let playbackStalledMessage = "__tsv_playback_stalled"
    public static let mediaGateRequestMessage = "__tsv_media_gate_request"
    public static let mediaGateDoneMessage = "__tsv_media_gate_done"
    public static let mediaStateMessagePrefix = "__tsv_media_state:"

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

    public static func mediaPolicyScript(paneMuted: Bool, hoverVideo: Bool, hoverAudio: Bool,
                                         savedVolume: Double? = nil, savedMuted: Bool? = nil) -> String {
        let mutedFlag = paneMuted ? "true" : "false"
        let hoverVideoFlag = hoverVideo ? "true" : "false"
        let hoverAudioFlag = hoverAudio ? "true" : "false"
        let savedVolumeLiteral = savedVolume.map { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), min(max($0, 0), 1)) } ?? "null"
        let savedMutedLiteral = savedMuted.map { $0 ? "true" : "false" } ?? "null"
        return """
        { window.__tsvMediaPolicy = { paneMuted: \(mutedFlag), hoverVideo: \(hoverVideoFlag), hoverAudio: \(hoverAudioFlag) };
        const isYouTube = /(^|\\.)youtube\\.|youtu\\.be/.test(location.hostname);
        const playerSelector = '#movie_player, #shorts-player';
        const previewSelector = '#preview-container, ytd-video-preview, #inline-preview-player';
        const forcedMuted = window.__tsvForcedMuted || (window.__tsvForcedMuted = new WeakMap());
        const scriptMuted = window.__tsvScriptMuted || (window.__tsvScriptMuted = new WeakSet());
        const mainVideos = window.__tsvMainVideos || (window.__tsvMainVideos = new WeakSet());
        const saved = window.__tsvSavedMediaState || (window.__tsvSavedMediaState = { volume: null, muted: null, applied: new WeakSet() });
        if (!saved.applied) saved.applied = new WeakSet();
        if (saved.volume === null && \(savedVolumeLiteral) !== null) saved.volume = \(savedVolumeLiteral);
        if (saved.muted === null && \(savedMutedLiteral) !== null) saved.muted = \(savedMutedLiteral);
        const postMediaState = (state) => { try { if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ipc) window.webkit.messageHandlers.ipc.postMessage('\(mediaStateMessagePrefix)' + JSON.stringify(state)); } catch (e) {} };
        const reportMainState = (v) => { try { const volume = typeof v.volume === 'number' ? v.volume : null; if (volume === null) return; const muted = forcedMuted.has(v) ? forcedMuted.get(v) : !!v.muted; saved.volume = volume; saved.muted = muted; const prev = window.__tsvLastMediaState; if (prev && prev.volume === volume && prev.muted === muted) return; window.__tsvLastMediaState = { volume: volume, muted: muted }; postMediaState(window.__tsvLastMediaState); } catch (e) {} };
        const restoreSavedState = (v) => { try { if (!v || (saved.volume === null && saved.muted === null)) return; if (saved.applied.has(v)) return; saved.applied.add(v); const p = window.__tsvMediaPolicy; if (typeof saved.volume === 'number' && isFinite(saved.volume)) v.volume = Math.max(0, Math.min(1, saved.volume)); if (typeof saved.muted === 'boolean') { if (p.paneMuted) { forcedMuted.set(v, saved.muted); v.muted = true; } else { forcedMuted.delete(v); v.muted = saved.muted; } } } catch (e) {} };
        const forceMuted = (v, mute) => { if (mute) { if (!forcedMuted.has(v)) forcedMuted.set(v, v.muted); else if (!v.muted) forcedMuted.set(v, false); if (!v.muted) v.muted = true; } else if (forcedMuted.has(v)) { const previous = forcedMuted.get(v); forcedMuted.delete(v); if (v.muted !== previous) v.muted = previous; } };
        const muteByScript = (v) => { if (!v.muted) { v.muted = true; scriptMuted.add(v); } };
        const releaseScriptMute = (v) => { if (scriptMuted.has(v)) { scriptMuted.delete(v); if (v.muted) v.muted = false; } };
        const applyMain = (v) => { restoreSavedState(v); const p = window.__tsvMediaPolicy; if (scriptMuted.has(v)) { scriptMuted.delete(v); if (p.paneMuted) { if (!forcedMuted.has(v)) forcedMuted.set(v, false); } else if (typeof saved.muted !== 'boolean' && v.muted) { v.muted = false; } } forceMuted(v, p.paneMuted); reportMainState(v); };
        const applyOne = (v) => { try { const p = window.__tsvMediaPolicy; const inPlayer = v.closest && v.closest(playerSelector); if (inPlayer) mainVideos.add(v); if (inPlayer || mainVideos.has(v)) { applyMain(v); return; } if (!v.closest || !v.closest(previewSelector)) { if (p.paneMuted) muteByScript(v); else releaseScriptMute(v); return; } if (!p.hoverVideo) { muteByScript(v); if (!v.paused) v.pause(); return; } const target = p.paneMuted || !p.hoverAudio; if (target) { muteByScript(v); } else { releaseScriptMute(v); } } catch (e) {} };
        const applyAll = () => { const p = window.__tsvMediaPolicy; const videos = Array.from(document.querySelectorAll('video')); if (!isYouTube) { if (!videos.length) return; const area = (v) => v.clientWidth * v.clientHeight; const main = videos.reduce((a, b) => area(b) > area(a) ? b : a); videos.forEach((v) => { try { if (v === main && area(v) > 0) { mainVideos.add(v); applyMain(v); } else if (v.muted !== true) { if (!forcedMuted.has(v)) forcedMuted.set(v, v.muted); v.muted = true; } } catch (e) {} }); return; } videos.forEach(applyOne); let st = document.getElementById('__tsvHoverCss'); const hn = (document.querySelector('[nonce]') || {}).nonce || ''; if (st && hn && st.nonce !== hn) { st.remove(); st = null; } if (!p.hoverVideo && !st) { const el = document.createElement('style'); el.id = '__tsvHoverCss'; if (hn) el.nonce = hn; el.textContent = '#preview-container{display:none!important}#thumbnail video{display:none!important}'; (document.head || document.documentElement).appendChild(el); } else if (p.hoverVideo && st) { st.remove(); } };
        const restoreState = (volume, muted) => { if (typeof volume === 'number' && isFinite(volume)) saved.volume = Math.max(0, Math.min(1, volume)); if (typeof muted === 'boolean') saved.muted = muted; saved.applied = new WeakSet(); applyAll(); };
        window.__tsvMediaPolicyAPI = { applyAll, applyOne, restoreState };
        applyAll();
        if (!window.__tsvMediaGuard) { window.__tsvMediaGuard = true; let mediaScheduled = { value: false }; const addedHasVideo = (m) => { const list = m.addedNodes; for (let i = 0; i < list.length; i++) { const n = list[i]; if (n.nodeName === 'VIDEO' || (n.querySelector && n.querySelector('video'))) return true; } return false; }; const ensureObserver = () => { if (window.__tsvMediaObserver || !document.documentElement) return; window.__tsvMediaObserver = new MutationObserver((mutations) => { if (mediaScheduled.value || document.hidden) return; let hasVideo = false; for (let i = 0; i < mutations.length; i++) { if (addedHasVideo(mutations[i])) { hasVideo = true; break; } } if (!hasVideo) return; mediaScheduled.value = true; setTimeout(() => { mediaScheduled.value = false; if (!document.hidden) applyAll(); }, 50); }).observe(document.documentElement, { childList: true, subtree: true }); }; ensureObserver(); document.addEventListener('DOMContentLoaded', ensureObserver); document.addEventListener('visibilitychange', () => { if (!document.hidden) applyAll(); }); const handleMediaEvent = (e) => { if (!(e.target instanceof HTMLVideoElement)) return; if ((e.type === 'emptied' || e.type === 'loadstart') && saved.applied) { try { saved.applied.delete(e.target); } catch (err) {} } if (isYouTube) applyOne(e.target); else applyAll(); }; ['play', 'playing', 'volumechange', 'emptied', 'loadstart'].forEach((name) => document.addEventListener(name, handleMediaEvent, true)); const blockHover = (e) => { if (!window.__tsvMediaPolicy.hoverVideo && e.target.closest && e.target.closest('#thumbnail')) e.stopPropagation(); }; document.addEventListener('mouseover', blockHover, true); document.addEventListener('mouseenter', blockHover, true); setInterval(() => { if (!document.hidden) applyAll(); }, 2000); } }
        """
    }

    /// 読み込み完了時に、保存した音量とミュート状態をメイン動画へ再適用する。
    public static func restoreMediaStateScript(volume: Double, muted: Bool) -> String {
        let volumeLiteral = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), min(max(volume, 0), 1))
        let mutedLiteral = muted ? "true" : "false"
        return """
        (() => { const api = window.__tsvMediaPolicyAPI; if (api && api.restoreState) { api.restoreState(\(volumeLiteral), \(mutedLiteral)); } })()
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
    /// 複数ペインの初期化が同時に行われるとChromium内部で固まることがあるため、最初の追加を保留し、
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

    /// YouTubeの画質を表示幅に応じて制限するスクリプト（試作）。
    /// 設定された段階（表示幅の上限と解像度の上限）に従い、区分内の画質へ制限する。最上段の上限以上の幅では自動へ戻す。
    /// 画質を上げる方向の切替には各境界から100pxの余裕を持たせ、境界付近の往復を防ぐ。
    /// 適用は明示トリガー（`trigger` が true の評価）でのみ開始し、常時ポーリングはしない。トリガー時にプレーヤーがまだ準備できていない場合と切替直後の検証だけ、完了が確認できるまで最大90秒間1秒刻みで追随し、完了・失敗・期限切れで追随を止める。明示トリガーでは30秒のクールダウンを解除し、設定の変更や再有効化では失敗記録も解除する。切替後に15秒で目標画質にならなければ自動へ戻し、その動画では以後切り替えない（非表示などで確認できない間は検証期限と追随期限を止める）。
    public static func autoQualityScript(enabled: Bool, tiers: [AutoQualityTier], trigger: Bool) -> String {
        let enabledFlag = enabled ? "true" : "false"
        let triggerFlag = trigger ? "true" : "false"
        let tierObjects: [[String: Any]] = tiers.map { ["maxWidth": $0.maxWidth, "quality": $0.quality] }
        let tiersJSON = (try? JSONSerialization.data(withJSONObject: tierObjects))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return """
        (() => {
          const enabled = \(enabledFlag);
          let tiers = \(tiersJSON);
          let tiersKey = JSON.stringify(tiers);
          if (window.__tsvAutoQualityAPI) { window.__tsvAutoQualityAPI.update(enabled, tiers, \(triggerFlag)); return; }
          const isYouTube = /(^|\\.)youtube\\.com$/.test(location.hostname) || /(^|\\.)youtu\\.be$/.test(location.hostname);
          const COOLDOWN_MS = 30000;
          const VERIFY_MS = 15000;
          const RETRY_MS = 90000;
          const order = ['highres', 'hd2160', 'hd1440', 'hd1080', 'hd720', 'large', 'medium', 'small', 'tiny'];
          let desired = enabled;
          let retryTimer = null;
          var retryStartedAt = 0;
          var hiddenSince = 0;
          let lastSwitchAt = 0;
          let lastApplied = null;
          let rangeApplied = false;
          let lastVideoKey = null;
          let pending = null;
          const failedKeys = new Set();
          const findPlayer = () => document.getElementById('movie_player') || document.querySelector('#shorts-player');
          const pickQuality = (preferred, available) => {
            if (!available || !available.length) return preferred;
            if (available.indexOf(preferred) >= 0) return preferred;
            const pIndex = order.indexOf(preferred);
            for (let i = pIndex + 1; i < order.length; i++) { if (available.indexOf(order[i]) >= 0) return order[i]; }
            return null;
          };
          const targetForWidth = (w, current) => {
            const foundIndex = tiers.findIndex((t) => w < t.maxWidth);
            const rawIndex = foundIndex < 0 ? tiers.length : foundIndex;
            const currentIndex = tiers.findIndex((t) => t.quality === current);
            if (currentIndex < 0) return rawIndex === tiers.length ? null : tiers[rawIndex].quality;
            if (rawIndex <= currentIndex) return tiers[rawIndex].quality;
            let allowed = currentIndex;
            while (allowed < tiers.length && w >= tiers[allowed].maxWidth + 100) allowed++;
            const resultIndex = Math.min(rawIndex, allowed);
            return resultIndex === tiers.length ? null : tiers[resultIndex].quality;
          };
          const restoreAuto = (player) => { try { if (player.setPlaybackQualityRange) player.setPlaybackQualityRange('auto', 'auto'); else if (player.setPlaybackQuality) player.setPlaybackQuality('default'); } catch (e) {} };
          const videoKey = () => {
            try {
              const u = new URL(location.href);
              if (u.pathname === '/watch') return 'watch:' + (u.searchParams.get('v') || '');
              if (u.pathname.indexOf('/shorts/') === 0 || u.pathname.indexOf('/live/') === 0) return 'path:' + u.pathname;
              return 'url:' + location.href;
            } catch (e) { return location.href; }
          };
          const pausePending = () => { if (pending && !pending.pausedAt) pending.pausedAt = Date.now(); };
          const resumePending = () => { if (pending && pending.pausedAt) { pending.deadline += Date.now() - pending.pausedAt; pending.pausedAt = null; } };
          const resumeRetry = () => { if (hiddenSince) { retryStartedAt += Date.now() - hiddenSince; hiddenSince = 0; } };
          const apply = () => {
            if (!desired || !isYouTube) return true;
            if (document.hidden) { pausePending(); if (!hiddenSince) hiddenSince = Date.now(); return false; }
            try {
              const player = findPlayer();
              if (!player || !(player.clientWidth > 0) || !player.setPlaybackQualityRange) { pausePending(); return false; }
              const videoEl = player.querySelector ? player.querySelector('video') : null;
              if (!videoEl || videoEl.readyState < 1 || !videoEl.currentSrc) { pausePending(); return false; }
              // 画質切替で currentSrc が変わっても同一動画なら新しい動画として扱わない。
              const key = videoKey();
              if (key !== lastVideoKey) { const hadRange = rangeApplied; lastVideoKey = key; lastApplied = null; pending = null; rangeApplied = false; if (hadRange) restoreAuto(player); }
              if (failedKeys.has(key)) return true;
              resumePending();
              resumeRetry();
              const now = Date.now();
              if (pending) {
                const q = player.getPlaybackQuality ? player.getPlaybackQuality() : null;
                const qIndex = q ? order.indexOf(q) : -1;
                const pIndex = order.indexOf(pending.label);
                if (q === pending.label || (qIndex > pIndex && pIndex >= 0)) { pending = null; }
                else if (now >= pending.deadline) { failedKeys.add(key); pending = null; lastApplied = null; rangeApplied = false; restoreAuto(player); return true; }
                else return false;
              }
              const target = targetForWidth(player.clientWidth, lastApplied);
              if (target === null) {
                if (!rangeApplied) return true;
                if (now - lastSwitchAt < COOLDOWN_MS) return false;
                restoreAuto(player); rangeApplied = false; lastApplied = null; lastSwitchAt = now; return true;
              }
              if (target === lastApplied) return true;
              if (now - lastSwitchAt < COOLDOWN_MS) return false;
              const levels = player.getAvailableQualityLevels ? player.getAvailableQualityLevels() : null;
              const label = pickQuality(target, levels);
              if (!label) return false;
              if (label === lastApplied) return true;
              player.setPlaybackQualityRange(label, label);
              lastApplied = label;
              rangeApplied = true;
              lastSwitchAt = now;
              pending = { label: label, deadline: now + VERIFY_MS };
              return false;
            } catch (e) { return false; }
          };
          const stopRetry = () => {
            if (retryTimer !== null && typeof clearInterval === 'function') { clearInterval(retryTimer); retryTimer = null; }
            hiddenSince = 0;
          };
          const runApply = () => {
            if (apply()) { stopRetry(); return; }
            retryStartedAt = Date.now();
            if (retryTimer === null) {
              retryTimer = setInterval(() => {
                resumeRetry();
                if (Date.now() - retryStartedAt > RETRY_MS) { stopRetry(); return; }
                if (apply()) stopRetry();
              }, 1000);
            }
          };
          const update = (next, nextTiers, trigger) => {
            const wasDesired = desired;
            desired = !!next;
            if (Array.isArray(nextTiers) && nextTiers.length) {
              const key = JSON.stringify(nextTiers);
              if (key !== tiersKey) { tiers = nextTiers; tiersKey = key; lastApplied = null; pending = null; failedKeys.clear(); lastSwitchAt = 0; }
            }
            if (!desired) {
              stopRetry();
              if (rangeApplied) { try { const player = findPlayer(); if (player) restoreAuto(player); } catch (e) {} rangeApplied = false; }
              lastApplied = null;
              pending = null;
              return;
            }
            if (!wasDesired) { failedKeys.clear(); lastSwitchAt = 0; }
            if (!trigger) return;
            lastSwitchAt = 0;
            runApply();
          };
          window.__tsvAutoQualityAPI = { update: update, apply: runApply, targetForWidth: targetForWidth, pickQuality: pickQuality };
          update(desired, tiers, \(triggerFlag));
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

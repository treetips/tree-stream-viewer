import JavaScriptCore
import WebKit
import XCTest
@testable import TreeStreamViewer

final class MediaPolicyTests: XCTestCase {
    private let prelude = """
    var window = this;
    var location = { hostname: 'www.youtube.com' };
    var __videos = [];
    var __elements = {};
    function __video(id, parent, muted) {
      var v = {
        id: id, parent: parent, muted: !!muted, paused: true, pauseCount: 0,
        pause: function() { this.pauseCount++; this.paused = true; },
        closest: function(sel) {
          if (sel.indexOf('#movie_player') >= 0 && this.parent === 'player') return {};
          if (sel.indexOf('#shorts-player') >= 0 && this.parent === 'shorts') return {};
          if (sel.indexOf('#preview-container') >= 0 && this.parent === 'preview') return {};
          if (sel.indexOf('ytd-video-preview') >= 0 && this.parent === 'ytd') return {};
          if (sel.indexOf('#inline-preview-player') >= 0 && this.parent === 'inline') return {};
          return null;
        },
        addEventListener: function() {}
      };
      __videos.push(v); __elements[id] = v; return v;
    }
    function __move(id, parent) { __elements[id].parent = parent; }
    function MutationObserver(cb) { this.observe = function() {}; }
    function setTimeout(fn) { return 0; }
    function setInterval(fn) { return 0; }
    function HTMLVideoElement() {}
    var document = {
      querySelectorAll: function(sel) { return sel === 'video' ? __videos.slice() : []; },
      getElementById: function(id) { return __elements[id] || null; },
      querySelector: function() { return null; },
      createElement: function() {
        return { id: '', nonce: '', textContent: '', remove: function() {}, appendChild: function() {} };
      },
      addEventListener: function() {},
      head: { appendChild: function() {} },
      documentElement: { appendChild: function() {} }
    };
    """

    private func makeContext() throws -> JSContext {
        let context = JSContext()!
        try evaluate(prelude, in: context)
        return context
    }

    @discardableResult
    private func evaluate(
        _ javaScript: String,
        in context: JSContext,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> JSValue {
        let value = context.evaluateScript(javaScript)
        if let exception = context.exception {
            XCTFail("JavaScript exception: \(exception.toString() ?? "")", file: file, line: line)
            throw NSError(domain: "MediaPolicyTests", code: 1)
        }
        return value ?? JSValue(undefinedIn: context)
    }

    private func applyPolicy(paneMuted: Bool, hoverVideo: Bool, hoverAudio: Bool, in context: JSContext) throws {
        let script = WebViewScripts.mediaPolicyScript(
            paneMuted: paneMuted, hoverVideo: hoverVideo, hoverAudio: hoverAudio)
        try evaluate(script, in: context)
    }

    private func muted(_ id: String, in context: JSContext) throws -> Bool {
        try evaluate("__elements['\(id)'].muted", in: context).toBool()
    }

    func testOnlyPreviewVideosFollowHoverSettings() throws {
        let context = try makeContext()
        try evaluate("""
        __video('main', 'player');
        __video('shorts', 'shorts');
        __video('preview', 'preview');
        __video('inline', 'inline');
        __video('ytd', 'ytd');
        __video('unknown', 'other');
        __video('unknownMuted', 'other', true);
        """, in: context)
        try applyPolicy(paneMuted: false, hoverVideo: true, hoverAudio: false, in: context)

        XCTAssertFalse(try muted("main", in: context))
        XCTAssertFalse(try muted("shorts", in: context))
        XCTAssertTrue(try muted("preview", in: context))
        XCTAssertTrue(try muted("inline", in: context))
        XCTAssertTrue(try muted("ytd", in: context))
        XCTAssertFalse(try muted("unknown", in: context))
        XCTAssertTrue(try muted("unknownMuted", in: context))
    }

    func testMainVideoMovedOutsidePlayerIsNotTreatedAsHoverVideo() throws {
        let context = try makeContext()
        try evaluate("__video('main', 'player');", in: context)
        try applyPolicy(paneMuted: false, hoverVideo: true, hoverAudio: false, in: context)

        // プレーヤーの再構築中に動画要素が一時的にプレーヤー外へ移動してもミュートしない。
        try evaluate("__move('main', 'other'); window.__tsvMediaPolicyAPI.applyAll();", in: context)
        XCTAssertFalse(try muted("main", in: context))

        try evaluate("__move('main', 'player'); window.__tsvMediaPolicyAPI.applyAll();", in: context)
        XCTAssertFalse(try muted("main", in: context))
    }

    func testPreviewMutedByScriptIsReleasedWhenMovedIntoMainPlayer() throws {
        let context = try makeContext()
        try evaluate("__video('video', 'preview');", in: context)
        try applyPolicy(paneMuted: false, hoverVideo: true, hoverAudio: false, in: context)
        XCTAssertTrue(try muted("video", in: context))

        try evaluate("__move('video', 'player'); window.__tsvMediaPolicyAPI.applyAll();", in: context)
        XCTAssertFalse(try muted("video", in: context))
    }

    func testPaneMuteRestoresMainVideoState() throws {
        let context = try makeContext()
        try evaluate("__video('main', 'player');", in: context)
        try applyPolicy(paneMuted: true, hoverVideo: true, hoverAudio: false, in: context)
        XCTAssertTrue(try muted("main", in: context))

        try applyPolicy(paneMuted: false, hoverVideo: true, hoverAudio: false, in: context)
        XCTAssertFalse(try muted("main", in: context))
    }

    func testPaneMuteKeepsPageMutedMainVideoMuted() throws {
        let context = try makeContext()
        try evaluate("__video('main', 'player', true);", in: context)
        try applyPolicy(paneMuted: true, hoverVideo: true, hoverAudio: false, in: context)
        try applyPolicy(paneMuted: false, hoverVideo: true, hoverAudio: false, in: context)
        XCTAssertTrue(try muted("main", in: context))
    }

    func testPageUnmuteDuringPaneMuteIsRefollowedAndRestored() throws {
        let context = try makeContext()
        try evaluate("__video('main', 'player');", in: context)
        try applyPolicy(paneMuted: true, hoverVideo: true, hoverAudio: false, in: context)
        try evaluate("__elements['main'].muted = false; window.__tsvMediaPolicyAPI.applyAll();", in: context)
        XCTAssertTrue(try muted("main", in: context))

        try applyPolicy(paneMuted: false, hoverVideo: true, hoverAudio: false, in: context)
        XCTAssertFalse(try muted("main", in: context))
    }

    func testUnknownVideoIsMutedOnlyWhilePaneIsMuted() throws {
        let context = try makeContext()
        try evaluate("__video('unknown', 'other');", in: context)
        try applyPolicy(paneMuted: false, hoverVideo: true, hoverAudio: false, in: context)
        XCTAssertFalse(try muted("unknown", in: context))

        try applyPolicy(paneMuted: true, hoverVideo: true, hoverAudio: false, in: context)
        XCTAssertTrue(try muted("unknown", in: context))

        try applyPolicy(paneMuted: false, hoverVideo: true, hoverAudio: false, in: context)
        XCTAssertFalse(try muted("unknown", in: context))
    }

    func testHoverDisabledPausesAndMutesPreviewOnly() throws {
        let context = try makeContext()
        try evaluate("__video('main', 'player'); var p = __video('preview', 'preview'); p.paused = false;", in: context)
        try applyPolicy(paneMuted: false, hoverVideo: false, hoverAudio: false, in: context)

        XCTAssertFalse(try muted("main", in: context))
        XCTAssertTrue(try muted("preview", in: context))
        let paused = try evaluate(
            "__elements['preview'].pauseCount === 1 && __elements['preview'].paused", in: context).toBool()
        XCTAssertTrue(paused)
    }

    func testStopHoverPreviewPausesOnlyPreviewVideos() throws {
        let context = try makeContext()
        try evaluate("""
        __video('main', 'player');
        var preview = __video('preview', 'preview');
        var thumb = __video('thumb', 'other');
        __elements['main'].paused = false;
        preview.paused = false;
        thumb.paused = false;
        var __containers = [{ querySelectorAll: function(sel) { return sel === 'video' ? [__elements['preview']] : []; } }];
        document.querySelectorAll = function(sel) {
          if (sel.indexOf('#thumbnail video') >= 0) return [__elements['thumb']];
          if (sel.indexOf('#preview-container') >= 0) return __containers;
          return [];
        };
        """, in: context)
        try evaluate(WebViewScripts.stopHoverPreviewScript, in: context)

        let mainPaused = try evaluate("__elements['main'].paused || __elements['main'].pauseCount > 0", in: context).toBool()
        let previewStopped = try evaluate("__elements['preview'].paused && __elements['preview'].pauseCount === 1", in: context).toBool()
        let thumbStopped = try evaluate("__elements['thumb'].paused && __elements['thumb'].pauseCount === 1", in: context).toBool()
        let mutedUnchanged = try evaluate("!__elements['main'].muted && !__elements['preview'].muted && !__elements['thumb'].muted", in: context).toBool()
        XCTAssertFalse(mainPaused)
        XCTAssertTrue(previewStopped)
        XCTAssertTrue(thumbStopped)
        XCTAssertTrue(mutedUnchanged)
    }

    func testHoverAudioEnabledKeepsPreviewUnmuted() throws {
        let context = try makeContext()
        try evaluate("__video('main', 'player'); __video('preview', 'preview');", in: context)
        try applyPolicy(paneMuted: false, hoverVideo: true, hoverAudio: true, in: context)
        XCTAssertFalse(try muted("main", in: context))
        XCTAssertFalse(try muted("preview", in: context))

        try applyPolicy(paneMuted: true, hoverVideo: true, hoverAudio: true, in: context)
        XCTAssertTrue(try muted("main", in: context))
        XCTAssertTrue(try muted("preview", in: context))

        try applyPolicy(paneMuted: false, hoverVideo: true, hoverAudio: true, in: context)
        XCTAssertFalse(try muted("main", in: context))
        XCTAssertFalse(try muted("preview", in: context))
    }

    private let maintenancePrelude = """
    var window = this;
    var __intervals = [];
    var __videos = [];
    var __mainVideo = null;
    var __messages = [];
    function setInterval(fn, ms) { __intervals.push({ fn: fn, ms: ms }); return __intervals.length; }
    function MediaSource() { this.readyState = 'open'; this._listeners = {}; }
    MediaSource.prototype.addEventListener = function(name, fn) { (this._listeners[name] = this._listeners[name] || []).push(fn); };
    MediaSource.prototype.addSourceBuffer = function() {
      var sb = {
        updating: false,
        buffered: { length: 1, start: function() { return 0; }, end: function() { return 1000; } },
        removed: [],
        remove: function(s, e) { this.removed.push([s, e]); this.updating = true; }
      };
      (this._buffers = this._buffers || []).push(sb);
      return sb;
    };
    var URL = {
      createObjectURL: function(obj) { return 'blob:test-' + (obj.__id || (obj.__id = Math.random())); },
      revokeObjectURL: function() {}
    };
    var sessionStorage = {
      _d: {},
      getItem: function(k) { return Object.prototype.hasOwnProperty.call(this._d, k) ? this._d[k] : null; },
      setItem: function(k, v) { this._d[k] = String(v); }
    };
    window.webkit = { messageHandlers: { ipc: { postMessage: function(m) { __messages.push(m); } } } };
    var document = {
      hidden: false,
      querySelectorAll: function(sel) { return sel === 'video' ? __videos.slice() : []; },
      querySelector: function(sel) { return sel === '#movie_player video' ? __mainVideo : null; }
    };
    """

    private func makeMaintenanceContext() throws -> JSContext {
        let context = JSContext()!
        try evaluate(maintenancePrelude, in: context)
        try evaluate(WebViewScripts.playbackMaintenanceScript, in: context)
        return context
    }

    func testPlaybackMaintenanceDoesNotModifyMediaSourceBuffers() throws {
        let context = try makeMaintenanceContext()
        try evaluate("""
        var ms = new MediaSource();
        var sb = ms.addSourceBuffer();
        var v = { currentSrc: URL.createObjectURL(ms), src: '', currentTime: 500, seeking: false, paused: false, buffered: { length: 1, end: function() { return 1000; } } };
        __videos.push(v);
        """, in: context)

        // バッファを直接削除するとライブ配信の音声だけが途切れるため、いかなるタイマーでも remove() を呼ばない。
        for interval in ["30000", "5000"] {
            try evaluate("__intervals.filter(function(i){return i.ms===\(interval);}).forEach(function(i){i.fn();});", in: context)
        }
        XCTAssertEqual(try evaluate("JSON.stringify(sb.removed)", in: context).toString(), "[]")
        XCTAssertEqual(try evaluate("__intervals.length", in: context).toInt32(), 1)

        // 二重注入してもタイマーは増えないこと。
        try evaluate(WebViewScripts.playbackMaintenanceScript, in: context)
        XCTAssertEqual(try evaluate("__intervals.length", in: context).toInt32(), 1)
    }

    func testPlaybackMaintenanceReportsPersistentStallWithCooldown() throws {
        let context = try makeMaintenanceContext()
        try evaluate("""
        var v = { currentSrc: 'blob:live', src: 'blob:live', currentTime: 100, paused: false, ended: false, seeking: false };
        __mainVideo = v;
        __videos.push(v);
        var tick = __intervals.filter(function(i){return i.ms===5000;})[0].fn;
        for (var i = 0; i < 12; i++) { tick(); }
        """, in: context)
        XCTAssertEqual(try evaluate("__messages.join(',')", in: context).toString(), WebViewScripts.playbackStalledMessage)

        // クールダウン中の連続停滞では再度通知せず、進行が戻れば停滞タイマーをリセットする。
        try evaluate("""
        for (var i = 0; i < 12; i++) { tick(); }
        v.currentTime += 5;
        tick();
        """, in: context)
        XCTAssertEqual(try evaluate("__messages.length", in: context).toInt32(), 1)

        // 一時停止中は停滞扱いしないこと。
        try evaluate("""
        v.paused = true;
        for (var i = 0; i < 20; i++) { tick(); }
        """, in: context)
        XCTAssertEqual(try evaluate("__messages.length", in: context).toInt32(), 1)
    }

    private let bufferTrimPrelude = """
    var window = this;
    var location = { hostname: 'www.youtube.com' };
    var __intervals = [];
    var __timeouts = [];
    var __videos = [];
    var __mainVideo = null;
    var __blobSeq = 0;
    var URL = {
      createObjectURL: function(obj) {
        var url = 'blob:test-' + (++__blobSeq);
        this._map = this._map || {};
        this._map[url] = obj;
        return url;
      },
      revokeObjectURL: function(url) {
        if (this._map) delete this._map[url];
      }
    };
    function setInterval(fn, ms) { __intervals.push({ fn: fn, ms: ms }); return __intervals.length; }
    function setTimeout(fn, ms) { __timeouts.push({ fn: fn, ms: ms }); return __timeouts.length; }
    function __runTimeouts() {
      var pending = __timeouts.splice(0, __timeouts.length);
      pending.forEach(function(t) { t.fn(); });
    }
    function __fireUpdateEnd(sb) {
      (sb._listeners.updateend || []).slice().forEach(function(fn) { fn(); });
    }
    function __makeSourceBuffer(ranges) {
      var sb = {
        updating: false,
        ranges: ranges,
        removed: [],
        _listeners: {},
        addEventListener: function(name, fn) {
          (this._listeners[name] = this._listeners[name] || []).push(fn);
        },
        remove: function(s, e) { this.removed.push([s, e]); }
      };
      sb.buffered = {
        get length() { return sb.ranges.length; },
        start: function(i) { return sb.ranges[i][0]; },
        end: function(i) { return sb.ranges[i][1]; }
      };
      return sb;
    }
    function MediaSource() { this.readyState = 'open'; this.sourceBuffers = []; }
    MediaSource.prototype.addSourceBuffer = function() {
      var sb = __makeSourceBuffer([[0, 1000]]);
      this.sourceBuffers.push(sb);
      return sb;
    };
    MediaSource.prototype.removeSourceBuffer = function(sb) {
      var i = Array.prototype.indexOf.call(this.sourceBuffers, sb);
      if (i >= 0) this.sourceBuffers.splice(i, 1);
    };
    function ManagedMediaSource() { this.readyState = 'open'; this.sourceBuffers = []; }
    ManagedMediaSource.prototype = Object.create(MediaSource.prototype);
    ManagedMediaSource.prototype.constructor = ManagedMediaSource;
    ManagedMediaSource.prototype.addSourceBuffer = function() {
      var sb = __makeSourceBuffer([[0, 1000]]);
      this.sourceBuffers.push(sb);
      return sb;
    };
    var document = {
      hidden: false,
      querySelector: function(sel) { return sel === '#movie_player video' ? __mainVideo : null; },
      querySelectorAll: function(sel) { return sel === 'video' ? __videos.slice() : []; }
    };
    """

    private func makeBufferTrimContext() throws -> JSContext {
        let context = JSContext()!
        try evaluate(bufferTrimPrelude, in: context)
        try evaluate(WebViewScripts.mediaBufferTrimScript, in: context)
        return context
    }

    private func runBufferTrim(in context: JSContext) throws {
        try evaluate("""
        __intervals.filter(function(i) { return i.ms === 30000; }).forEach(function(i) { i.fn(); });
        """, in: context)
    }

    func testBufferTrimRemovesOnlyOldRangesOnYouTube() throws {
        let context = try makeBufferTrimContext()
        try evaluate("""
        var ms = new MediaSource();
        var audio = ms.addSourceBuffer();
        var video = ms.addSourceBuffer();
        var v = { currentTime: 500, paused: false, ended: false, seeking: false };
        v.src = URL.createObjectURL(ms);
        __mainVideo = v;
        __videos.push(v);
        """, in: context)
        try runBufferTrim(in: context)

        XCTAssertEqual(try evaluate("JSON.stringify(audio.removed)", in: context).toString(), "[[0,440]]")
        XCTAssertEqual(try evaluate("JSON.stringify(video.removed)", in: context).toString(), "[[0,440]]")

        // 二重注入してもタイマーは増えない。
        try evaluate(WebViewScripts.mediaBufferTrimScript, in: context)
        XCTAssertEqual(try evaluate("__intervals.length", in: context).toInt32(), 1)
    }

    func testBufferTrimSkipsWhileNotActivelyPlayingOrNearBufferedStart() throws {
        let context = try makeBufferTrimContext()
        try evaluate("""
        var ms = new MediaSource();
        var sb = ms.addSourceBuffer();
        var v = { currentTime: 500, paused: false, ended: false, seeking: false };
        v.src = URL.createObjectURL(ms);
        __mainVideo = v;
        __videos.push(v);
        """, in: context)

        for condition in [
            "v.currentTime = 30;",
            "v.currentTime = 500; v.paused = true;",
            "v.paused = false; v.seeking = true;",
            "v.seeking = false; document.hidden = true;",
            "document.hidden = false; sb.updating = true;",
            "sb.updating = false; sb.ranges = [[450, 1000]];",
        ] {
            try evaluate(condition, in: context)
            try runBufferTrim(in: context)
            XCTAssertEqual(try evaluate("sb.removed.length", in: context).toInt32(), 0, condition)
        }

        try evaluate("sb.ranges = [[100, 1000]];", in: context)
        try runBufferTrim(in: context)
        XCTAssertEqual(try evaluate("JSON.stringify(sb.removed)", in: context).toString(), "[[100,440]]")
    }

    func testBufferTrimRetriesAfterUpdateEndAndRespectsGap() throws {
        let context = try makeBufferTrimContext()
        try evaluate("""
        var ms = new MediaSource();
        var sb = ms.addSourceBuffer();
        var v = { currentTime: 500, paused: false, ended: false, seeking: false };
        v.src = URL.createObjectURL(ms);
        __mainVideo = v;
        __videos.push(v);
        sb.updating = true;
        """, in: context)

        // 更新中は削除せず、updateend後に遅延して再試行する。
        try runBufferTrim(in: context)
        try evaluate("sb.updating = false; __fireUpdateEnd(sb);", in: context)
        XCTAssertEqual(try evaluate("__timeouts.length", in: context).toInt32(), 1)
        try evaluate("__runTimeouts();", in: context)
        XCTAssertEqual(try evaluate("JSON.stringify(sb.removed)", in: context).toString(), "[[0,440]]")

        // 直前の削除から間を置かずupdateendが来ても再削除しない。
        try evaluate("sb.ranges = [[0, 1000]]; sb.updating = true; sb.updating = false; __fireUpdateEnd(sb); __runTimeouts();", in: context)
        XCTAssertEqual(try evaluate("sb.removed.length", in: context).toInt32(), 1)
    }

    func testBufferTrimDoesNotTrimOtherVideos() throws {
        let context = try makeBufferTrimContext()
        try evaluate("""
        var mainMS = new MediaSource();
        var mainSB = mainMS.addSourceBuffer();
        var previewMS = new MediaSource();
        var previewSB = previewMS.addSourceBuffer();
        var v = { currentTime: 500, paused: false, ended: false, seeking: false };
        v.src = URL.createObjectURL(mainMS);
        __mainVideo = v;
        __videos.push(v);
        var preview = { currentTime: 5, paused: false, ended: false, seeking: false };
        preview.src = URL.createObjectURL(previewMS);
        __videos.push(preview);
        """, in: context)
        try runBufferTrim(in: context)

        XCTAssertEqual(try evaluate("JSON.stringify(mainSB.removed)", in: context).toString(), "[[0,440]]")
        XCTAssertEqual(try evaluate("JSON.stringify(previewSB.removed)", in: context).toString(), "[]")
    }

    func testBufferTrimMatchesMediaSourceAttachedViaSrcObject() throws {
        let context = try makeBufferTrimContext()
        try evaluate("""
        var ms = new ManagedMediaSource();
        var sb = ms.addSourceBuffer();
        var v = { currentTime: 500, paused: false, ended: false, seeking: false, srcObject: ms };
        __mainVideo = v;
        __videos.push(v);
        """, in: context)
        try runBufferTrim(in: context)
        XCTAssertEqual(try evaluate("JSON.stringify(sb.removed)", in: context).toString(), "[[0,440]]")
    }

    func testBufferTrimPrunesRemovedSourceBuffersEvenWhileHidden() throws {
        let context = try makeBufferTrimContext()
        try evaluate("""
        var ms = new MediaSource();
        var kept = ms.addSourceBuffer();
        var dropped = ms.addSourceBuffer();
        var v = { currentTime: 500, paused: false, ended: false, seeking: false };
        v.src = URL.createObjectURL(ms);
        __mainVideo = v;
        __videos.push(v);
        ms.removeSourceBuffer(dropped);
        dropped.updating = true;
        document.hidden = true;
        """, in: context)
        try runBufferTrim(in: context)
        try evaluate("document.hidden = false;", in: context)
        try runBufferTrim(in: context)

        XCTAssertEqual(try evaluate("JSON.stringify(kept.removed)", in: context).toString(), "[[0,440]]")
        XCTAssertEqual(try evaluate("JSON.stringify(dropped.removed)", in: context).toString(), "[]")
    }

    func testBufferTrimAlsoWrapsManagedMediaSource() throws {
        let context = try makeBufferTrimContext()
        try evaluate("""
        var ms = new ManagedMediaSource();
        var sb = ms.addSourceBuffer();
        var v = { currentTime: 500, paused: false, ended: false, seeking: false };
        v.src = URL.createObjectURL(ms);
        __mainVideo = v;
        __videos.push(v);
        """, in: context)
        try runBufferTrim(in: context)
        XCTAssertEqual(try evaluate("JSON.stringify(sb.removed)", in: context).toString(), "[[0,440]]")
    }

    func testBufferTrimIsDisabledOutsideYouTube() throws {
        let context = JSContext()!
        try evaluate(bufferTrimPrelude.replacingOccurrences(of: "www.youtube.com", with: "example.com"), in: context)
        try evaluate(WebViewScripts.mediaBufferTrimScript, in: context)
        try evaluate("""
        var ms = new MediaSource();
        var sb = ms.addSourceBuffer();
        var v = { currentTime: 500, paused: false, ended: false, seeking: false };
        v.src = URL.createObjectURL(ms);
        __mainVideo = v;
        __videos.push(v);
        """, in: context)
        try runBufferTrim(in: context)
        XCTAssertEqual(try evaluate("__intervals.length", in: context).toInt32(), 0)
        XCTAssertEqual(try evaluate("JSON.stringify(sb.removed)", in: context).toString(), "[]")
    }

    private func makeSuspensionContext() throws -> JSContext {
        let context = JSContext()!
        try evaluate("""
        var window = this;
        var __videos = [];
        function __makeVideo(paused, preview) {
          return {
            paused: paused, ended: false, playCount: 0, pauseCount: 0,
            pause: function() { this.paused = true; this.pauseCount++; },
            play: function() { this.paused = false; this.playCount++; return { catch: function() {} }; },
            closest: function(sel) { return preview ? {} : null; }
          };
        }
        var document = {
          querySelectorAll: function(sel) { return sel === 'video' ? __videos.slice() : []; }
        };
        """, in: context)
        return context
    }

    func testPlaybackSuspensionPausesAndResumesOnlyAutoPausedMainVideos() throws {
        let context = try makeSuspensionContext()
        try evaluate("""
        var mainA = __makeVideo(false, false);
        var mainB = __makeVideo(true, false); // 元から停止している動画
        var preview = __makeVideo(false, true);
        __videos = [mainA, mainB, preview];
        """, in: context)

        try evaluate(WebViewScripts.playbackSuspensionScript(suspended: true), in: context)
        try evaluate(WebViewScripts.playbackSuspensionScript(suspended: true), in: context)
        XCTAssertEqual(try evaluate("mainA.paused", in: context).toBool(), true)
        XCTAssertEqual(try evaluate("mainA.pauseCount", in: context).toInt32(), 1)
        XCTAssertEqual(try evaluate("preview.paused", in: context).toBool(), false)

        try evaluate(WebViewScripts.playbackSuspensionScript(suspended: false), in: context)
        XCTAssertEqual(try evaluate("mainA.paused", in: context).toBool(), false)
        XCTAssertEqual(try evaluate("mainA.playCount", in: context).toInt32(), 1)
        // 元から停止していた動画は自動再生しない。
        XCTAssertEqual(try evaluate("mainB.playCount", in: context).toInt32(), 0)
        XCTAssertEqual(try evaluate("mainB.paused", in: context).toBool(), true)
    }

    func testTileAnimationPauseScriptTogglesStyleElementWithoutTouchingDisplay() throws {
        let context = JSContext()!
        try evaluate("""
        var __styles = {};
        var document = {
          getElementById: function(id) { return __styles[id] || null; },
          querySelector: function() { return null; },
          createElement: function() {
            var el = { id: '', nonce: '', textContent: '', removed: false,
              remove: function() { delete __styles[this.id]; } };
            return el;
          },
          head: { appendChild: function(el) { __styles[el.id] = el; } },
          documentElement: { appendChild: function(el) { __styles[el.id] = el; } }
        };
        """, in: context)

        try evaluate(WebViewScripts.tileAnimationPauseScript(paused: true), in: context)
        let css = try evaluate("__styles['__tsvInactiveTileStyle'].textContent", in: context).toString() ?? ""
        XCTAssertTrue(css.contains("animation-play-state: paused"))
        XCTAssertFalse(css.contains("display"))

        try evaluate(WebViewScripts.tileAnimationPauseScript(paused: false), in: context)
        XCTAssertEqual(try evaluate("Object.keys(__styles).length", in: context).toInt32(), 0)
    }

    func testUserCSSReEvaluationKeepsIntervalKeyFresh() throws {
        let context = JSContext()!
        try evaluate("""
        var window = this;
        var location = { href: 'https://www.youtube.com/watch?v=abc' };
        var __els = {};
        var __appendCount = 0;
        var __tick = null;
        function setInterval(fn, ms) { __tick = fn; return 1; }
        var document = {
          querySelector: function(sel) {
            if (sel.indexOf('[nonce]') >= 0) return null;
            var m = sel.match(/data-tsv-usercss="([^"]+)"/);
            return m ? (__els[m[1]] || null) : null;
          },
          querySelectorAll: function(sel) {
            if (sel === 'style[data-tsv-usercss]') {
              var out = []; for (var k in __els) out.push(__els[k]); return out;
            }
            return [];
          },
          createElement: function() {
            var el = { textContent: '', nonce: '', attrs: {}, remove: function() {},
              setAttribute: function(k, v) { this.attrs[k] = v; __els[v] = this; } };
            return el;
          },
          addEventListener: function() {},
          head: { appendChild: function() { __appendCount++; } },
          documentElement: { appendChild: function() { __appendCount++; } }
        };
        """, in: context)

        let s1 = UserCSSStyle(name: "a", urlRegex: "youtube", css: "body{color:red}")
        let s2 = UserCSSStyle(id: s1.id, name: "a", urlRegex: "youtube", css: "body{color:blue}")
        try evaluate(WebViewScripts.userCSSScript(styles: [s1]), in: context)
        XCTAssertEqual(try evaluate("__appendCount", in: context).toInt32(), 1)
        try evaluate("__tick();", in: context)
        XCTAssertEqual(try evaluate("__appendCount", in: context).toInt32(), 1)

        // 同じドキュメントで内容を変更して再評価した後、interval を回しても再適用が繰り返されないこと。
        try evaluate(WebViewScripts.userCSSScript(styles: [s2]), in: context)
        XCTAssertEqual(try evaluate("__appendCount", in: context).toInt32(), 1)
        try evaluate("__tick(); __tick();", in: context)
        XCTAssertEqual(try evaluate("__appendCount", in: context).toInt32(), 1)
        XCTAssertEqual(try evaluate("Object.values(__els)[0].textContent", in: context).toString(), "body{color:blue}")
    }

    func testAdBlockRulesExcludeMainFrameAndCompileSuccessfully() throws {
        let data = try XCTUnwrap(AdBlockContentRules.encodedJSON.data(using: .utf8))
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertFalse(rules.isEmpty)
        for rule in rules {
            let trigger = try XCTUnwrap(rule["trigger"] as? [String: Any])
            let resourceTypes = try XCTUnwrap(trigger["resource-type"] as? [String])
            let loadTypes = try XCTUnwrap(trigger["load-type"] as? [String])
            XCTAssertEqual(loadTypes, ["third-party"], "サードパーティの要求だけを対象にすること")
            XCTAssertFalse(resourceTypes.contains("document"), "メインフレームを遮断しないこと")
            XCTAssertFalse(resourceTypes.contains("popup"), "ポップアップを遮断しないこと")
            let filter = try XCTUnwrap(trigger["url-filter"] as? String)
            XCTAssertFalse(filter.contains("googlevideo.com"), "映像・音声CDNを対象外にすること")
        }

        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let expectation = expectation(description: "compile content rule list")
        store.compileContentRuleList(
            forIdentifier: "test-" + AdBlockContentRules.identifier,
            encodedContentRuleList: AdBlockContentRules.encodedJSON
        ) { list, error in
            XCTAssertNil(error)
            XCTAssertNotNil(list)
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 15)
    }
}

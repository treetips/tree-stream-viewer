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

    func testPlaybackMaintenancePrunesOnlyOldBackBuffer() throws {
        let context = try makeMaintenanceContext()
        try evaluate("""
        var ms = new MediaSource();
        var sb = ms.addSourceBuffer();
        var v = { currentSrc: URL.createObjectURL(ms), src: '', currentTime: 500, seeking: false, paused: false, buffered: { length: 1, end: function() { return 1000; } } };
        __videos.push(v);
        """, in: context)

        try evaluate("__intervals.filter(function(i){return i.ms===30000;})[0].fn()", in: context)
        let removed = try evaluate("JSON.stringify(sb.removed)", in: context).toString()
        XCTAssertEqual(removed, "[[0,120]]")

        // updating 中は再度 remove しないこと、二重注入してもタイマーが増えないこと。
        try evaluate("__intervals.filter(function(i){return i.ms===30000;})[0].fn()", in: context)
        try evaluate(WebViewScripts.playbackMaintenanceScript, in: context)
        XCTAssertEqual(try evaluate("sb.removed.length", in: context).toInt32(), 1)
        XCTAssertEqual(try evaluate("__intervals.length", in: context).toInt32(), 2)
    }

    func testPlaybackMaintenanceSkipsRecentBackBuffer() throws {
        let context = try makeMaintenanceContext()
        try evaluate("""
        var ms = new MediaSource();
        var sb = ms.addSourceBuffer();
        var v = { currentSrc: URL.createObjectURL(ms), src: '', currentTime: 80, seeking: false, paused: false, buffered: { length: 1, end: function() { return 1000; } } };
        __videos.push(v);
        __intervals.filter(function(i){return i.ms===30000;})[0].fn();
        """, in: context)
        XCTAssertEqual(try evaluate("sb.removed.length", in: context).toInt32(), 0)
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

    private func makeAutoQualityContext(hostname: String = "www.youtube.com") throws -> JSContext {
        let context = JSContext()!
        try evaluate("""
        var window = this;
        var location = { hostname: '\(hostname)' };
        var __intervals = [];
        function setInterval(fn, ms) { __intervals.push({ fn: fn, ms: ms }); return __intervals.length; }
        function clearInterval(id) {}
        var player = {
          clientWidth: 500, levels: ['medium', 'large', 'hd720', 'hd1080'], setCalls: [],
          videoObj: { currentSrc: 'blob:video-1' },
          querySelector: function(sel) { return sel === 'video' ? this.videoObj : null; },
          getAvailableQualityLevels: function() { return this.levels; },
          setPlaybackQuality: function(level) { this.setCalls.push(level); }
        };
        var document = {
          hidden: false,
          getElementById: function(id) { return id === 'movie_player' ? player : null; },
          querySelector: function() { return null; }
        };
        """, in: context)
        return context
    }

    func testAutoQualityAdjustsByPlayerWidthWithoutFightingManualChoice() throws {
        let context = try makeAutoQualityContext()
        try evaluate(WebViewScripts.autoQualityScript(enabled: true), in: context)
        XCTAssertEqual(try evaluate("JSON.stringify(player.setCalls)", in: context).toString(), "[\"large\"]")
        XCTAssertEqual(try evaluate("__intervals.length", in: context).toInt32(), 1)

        // 同じサイズ区分では再指定しない（手動変更を上書きしない）。
        try evaluate("player.setPlaybackQuality('hd720'); player.setCalls = []; window.__tsvAutoQualityAPI.apply();", in: context)
        XCTAssertEqual(try evaluate("player.setCalls.length", in: context).toInt32(), 0)

        try evaluate("player.clientWidth = 900; window.__tsvAutoQualityAPI.apply();", in: context)
        XCTAssertEqual(try evaluate("player.setCalls.join(',')", in: context).toString(), "")
        try evaluate("player.clientWidth = 1279; window.__tsvAutoQualityAPI.apply();", in: context)
        XCTAssertEqual(try evaluate("player.setCalls.join(',')", in: context).toString(), "")
        try evaluate("player.clientWidth = 1280; window.__tsvAutoQualityAPI.apply();", in: context)
        XCTAssertEqual(try evaluate("player.setCalls.join(',')", in: context).toString(), "hd1080")
        try evaluate("player.clientWidth = 800; window.__tsvAutoQualityAPI.apply();", in: context)
        XCTAssertEqual(try evaluate("player.setCalls.join(',')", in: context).toString(), "hd1080,large")

        // SPA 遷移で動画が変わり同じサイズ区分のままでも画質を適用し直す。
        try evaluate("player.videoObj.currentSrc = 'blob:video-2'; window.__tsvAutoQualityAPI.apply();", in: context)
        XCTAssertEqual(try evaluate("player.setCalls.join(',')", in: context).toString(), "hd1080,large,large")
        try evaluate("player.setCalls = [];", in: context)

        // 非表示中は切り替えない。
        try evaluate("document.hidden = true; player.clientWidth = 400; window.__tsvAutoQualityAPI.apply();", in: context)
        XCTAssertEqual(try evaluate("player.setCalls.length", in: context).toInt32(), 0)
        try evaluate("document.hidden = false;", in: context)

        // スクリプト再評価（設定の ON→ON 再適用）でもタイマーを増やさない。
        try evaluate(WebViewScripts.autoQualityScript(enabled: true), in: context)
        XCTAssertEqual(try evaluate("__intervals.length", in: context).toInt32(), 1)

        // 無効化すると自動画質へ戻し、以降の apply では変更しない。
        try evaluate(WebViewScripts.autoQualityScript(enabled: false), in: context)
        XCTAssertEqual(try evaluate("player.setCalls[player.setCalls.length - 1]", in: context).toString(), "default")
        let countAfterDisable = try evaluate("player.setCalls.length", in: context).toInt32()
        try evaluate("player.clientWidth = 500; window.__tsvAutoQualityAPI.apply();", in: context)
        XCTAssertEqual(try evaluate("player.setCalls.length", in: context).toInt32(), countAfterDisable)
    }

    func testAutoQualityFallsBackToAvailableLevelAndSkipsNonYouTube() throws {
        let context = try makeAutoQualityContext()
        try evaluate("""
        player.clientWidth = 1600;
        player.levels = ['large', 'hd720'];
        """, in: context)
        try evaluate(WebViewScripts.autoQualityScript(enabled: true), in: context)
        XCTAssertEqual(try evaluate("player.setCalls.join(',')", in: context).toString(), "hd720")

        let otherContext = try makeAutoQualityContext(hostname: "example.com")
        try evaluate(WebViewScripts.autoQualityScript(enabled: true), in: otherContext)
        XCTAssertEqual(try evaluate("player.setCalls.length", in: otherContext).toInt32(), 0)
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

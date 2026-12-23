import JavaScriptCore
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
}

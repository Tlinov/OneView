import Foundation
@testable import OneView
import Testing
import WebKit

extension TextDocumentEditorIntegrationTests {
    @Test(arguments: [TextDocumentViewMode.source, .automatic])
    func wheelMotionKeepsWrappedLinesInView(_ mode: TextDocumentViewMode) async throws {
        let source = (1 ... 1200).map { line in
            "Paragraph \(line). " + String(repeating: "Some **formatted** text that wraps. ", count: 9)
        }.joined(separator: "\n")
        let document = EditableTextDocument(
            url: temporaryURL(extension: "txt"),
            format: .source(.plain),
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document, viewMode: mode)
        defer { window.orderOut(nil) }
        _ = try await waitForSource(source, in: webView)
        let value = try await WebKitFrameProbe().callAsyncJavaScript(
            wheelMotionProbe, in: webView, timeout: .seconds(8)
        )
        let result = try #require(value as? String)
        let checks = try JSONDecoder().decode([String: Bool].self, from: Data(result.utf8))
        for (behavior, passed) in checks {
            #expect(passed, "\(behavior)")
        }
        #expect(try await MermaidDiagramIntegrationHarness.rendererState(webView).source == source)
    }
}

private let wheelMotionProbe = """
const scroller = document.querySelector('.cm-scroller');
const content = document.querySelector('.cm-content');
const wheel = (deltaY, options = {}, target = content) => {
  const event = new WheelEvent('wheel', { bubbles: true, cancelable: true, deltaY, ...options });
  target.dispatchEvent(event);
  return event.defaultPrevented;
};
// WebKit suspends rAF for a fully occluded test window. The actual scroll
// delta is still checked synchronously and every layout sample must cover
// the viewport. A visible desktop always waits for the real frame.
const frame = () => new Promise(resolve => {
  const id = requestAnimationFrame(() => { clearTimeout(timer); resolve(); });
  const timer = setTimeout(() => {
    if (document.hidden) { cancelAnimationFrame(id); resolve(); }
  }, 50);
});
const checks = {};
for (const delta of [160, 730, 1150, -680]) {
  const before = scroller.scrollTop;
  const target = document.querySelector('.cm-gutters') || content;
  checks['Scroll by ' + delta + ' on the input turn'] = wheel(delta, {}, target)
    && scroller.scrollTop - before === delta;
  await frame();
  const {top, bottom} = scroller.getBoundingClientRect();
  const lines = [...content.querySelectorAll('.cm-line')].map(line => line.getBoundingClientRect());
  checks['Wrapped rows cover the viewport after ' + delta] = [1, (bottom - top) / 2, bottom - top - 1]
    .every(offset => lines.some(rect => rect.top <= top + offset && rect.bottom > top + offset));
}
const before = scroller.scrollTop;
for (let i = 0; i < 8; i++) wheel(0.25);
checks['Slow trackpad deltas accumulate'] = scroller.scrollTop === before + 2;
const beforePage = scroller.scrollTop;
wheel(1, {deltaMode: WheelEvent.DOM_DELTA_PAGE});
checks['Page units use the viewport height'] = scroller.scrollTop === beforePage + scroller.clientHeight;
const beforeLine = scroller.scrollTop;
wheel(-1, {deltaMode: WheelEvent.DOM_DELTA_LINE});
checks['Line units follow the current typography'] = Math.abs(beforeLine - scroller.scrollTop
  - parseFloat(getComputedStyle(scroller).lineHeight)) <= 1;
const after = scroller.scrollTop;
checks['Zoom and horizontal gestures keep their native handlers'] =
  [{ctrlKey:true}, {metaKey:true}, {shiftKey:true}, {deltaX:50}, {cancelable:false}]
    .every(options => !wheel(12, options))
  && scroller.scrollTop === after;
const nested = document.createElement('div');
nested.style.cssText = 'position:absolute;height:40px;width:40px;overflow:auto';
nested.innerHTML = '<div style="height:200px"></div>';
scroller.append(nested);
checks['A nested viewport consumes its own gesture'] = !wheel(30, {}, nested.firstChild)
  && scroller.scrollTop === after;
nested.scrollTop = nested.scrollHeight;
checks['A nested viewport at its edge lets the document scroll'] = wheel(30, {}, nested.firstChild)
  && scroller.scrollTop === after + 30;
nested.remove();
return JSON.stringify(checks);
"""

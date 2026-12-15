import Foundation
@testable import OneView
import Testing
import WebKit

extension TextDocumentEditorIntegrationTests {
    @Test func hoveringLineNumbersFocusesDigitsAndScrollsByLogicalLines() async throws {
        let source = (1 ... 120).map { line in
            if line.isMultiple(of: 2) {
                return ""
            }
            let repeated = String(
                repeating: "Wrapped paragraph segment for testing line stepping. ",
                count: 6
            )
            return "Line \(line). " + repeated
        }.joined(separator: "\n")
        let document = EditableTextDocument(
            url: temporaryURL(extension: "txt"),
            format: .source(.plain),
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(
            for: document,
            viewMode: .source
        )
        defer { window.orderOut(nil) }
        window.setContentSize(CGSize(width: 900, height: 620))
        window.contentView?.layoutSubtreeIfNeeded()
        _ = try await waitForSource(source, in: webView)
        if let editor = webView as? TextDocumentWebView {
            try await waitUntil("source viewport is settled") { editor.isDocumentViewportSettled }
        }

        let result = try await MermaidDiagramIntegrationHarness.callAsync(webView, gutterNavigationProbe)
        let checks = try JSONDecoder().decode([String: Bool].self, from: Data(result.utf8))
        for (behavior, passed) in checks {
            #expect(passed, "\(behavior)")
        }
        if let editor = webView as? TextDocumentWebView {
            try await waitUntil("gutter bounds reported to native web view") {
                editor.lineNumbersBounds != nil
            }
        }
        #expect(try await MermaidDiagramIntegrationHarness.rendererState(webView).source == source)
    }
}

private let gutterNavigationProbe = """
const editor = document.querySelector('.cm-editor');
const scroller = document.querySelector('.cm-scroller');
const lineNumbers = document.querySelector('.cm-lineNumbers');
const content = document.querySelector('.cm-content');
const frame = () => new Promise(requestAnimationFrame);

// Scroll into the middle of the document so both wrapped and empty lines are visible.
scroller.scrollTop = 900;
await frame();
await frame();

const scrollerRect = scroller.getBoundingClientRect();
const visibleDigits = () => [...lineNumbers.children].filter(
  el => el instanceof HTMLElement && el.style.visibility !== 'hidden' && el.textContent.trim().length > 0
);
const onScreenDigits = () => visibleDigits().filter(el => {
  const r = el.getBoundingClientRect();
  return r.top >= scrollerRect.top + 40 && r.top <= scrollerRect.bottom - 80;
});
const focusedDigit = () => lineNumbers.querySelector('.oneview-gutter-focus-current');
const nearDigits = () => [...lineNumbers.querySelectorAll('.oneview-gutter-focus-near')];
const digitForLine = (n) => visibleDigits().find(el => Number.parseInt(el.textContent.trim(), 10) === n);

const checks = {};
const digits = onScreenDigits();
const midDigit = digits[Math.floor(digits.length / 2)];
const startLine = Number.parseInt(midDigit.textContent.trim(), 10);
const startRect = midDigit.getBoundingClientRect();
const pointerX = startRect.left + startRect.width / 2;
const pointerY = startRect.top + 10;

midDigit.dispatchEvent(new PointerEvent('pointermove', {
  bubbles: true, clientX: pointerX, clientY: pointerY, pointerType: 'mouse',
}));
await frame();

checks['Hovering a line number marks gutter hover state'] = editor.hasAttribute('data-oneview-gutter-hover');
checks['Hovered digit gets current focus'] =
  Number.parseInt(focusedDigit()?.textContent?.trim() ?? '', 10) === startLine;
const expectedNeighbors = [startLine - 1, startLine + 1].filter(n => digitForLine(n));
const actualNeighbors = nearDigits()
  .map(el => Number.parseInt(el.textContent.trim(), 10))
  .sort((a, b) => a - b);
checks['Adjacent digits receive near focus'] =
  JSON.stringify(actualNeighbors) === JSON.stringify(expectedNeighbors);
checks['Hovered logical line receives subtle line highlight'] =
  Boolean(content.querySelector('.oneview-gutter-hover-line'));

const focusedStyle = getComputedStyle(focusedDigit());
checks['Focused digit scales up visually'] = focusedStyle.transform !== 'none';

// Step forward by 1 logical line using a line-height pixel delta over the gutter.
const beforeScroll = scroller.scrollTop;
const wheelLine = (deltaY, extra = {}) => {
  const target = focusedDigit() || lineNumbers;
  const event = new WheelEvent('wheel', {
    bubbles: true,
    cancelable: true,
    deltaY,
    clientX: pointerX,
    clientY: pointerY,
    ...extra,
  });
  target.dispatchEvent(event);
  return event.defaultPrevented;
};

const steppedDown = wheelLine(20);
await frame();
checks['Wheel over line numbers intercepts vertical scroll'] = steppedDown;
const focusedAfterStep = focusedDigit();
if (!focusedAfterStep) {
  throw new Error(JSON.stringify({
    startLine,
    beforeScroll,
    afterScroll: scroller.scrollTop,
    hasHoverAttr: editor.hasAttribute('data-oneview-gutter-hover'),
    hoverLineCount: content.querySelectorAll('.oneview-gutter-hover-line').length,
    visibleRange: visibleDigits().map(el => el.textContent.trim()).slice(0, 5),
    visibleTail: visibleDigits().map(el => el.textContent.trim()).slice(-5),
  }));
}
checks['One wheel step advances focus by exactly 1 logical line'] =
  Number.parseInt(focusedAfterStep.textContent?.trim() ?? '', 10) === startLine + 1;
checks['Stepping down scrolls viewport forward'] = scroller.scrollTop > beforeScroll;
const nextDigitRect = focusedAfterStep.getBoundingClientRect();
checks['Next focused digit lands under the pointer focal slot'] = Math.abs((nextDigitRect.top + 10) - pointerY) <= 4;

// Step forward a second time (crossing a multi-row wrapped line or empty line) and then step back up.
const beforeSecondStep = scroller.scrollTop;
wheelLine(20);
await frame();
checks['Second step advances to startLine + 2'] =
  Number.parseInt(focusedDigit()?.textContent?.trim() ?? '', 10) === startLine + 2;
checks['Wrapped line step moves proportionally across the whole paragraph'] = scroller.scrollTop > beforeSecondStep;

wheelLine(-20);
await frame();
checks['Stepping up returns focus to startLine + 1'] =
  Number.parseInt(focusedDigit()?.textContent?.trim() ?? '', 10) === startLine + 1;

// Zoom and horizontal gestures still pass through unhandled.
const scrollBeforeModified = scroller.scrollTop;
checks['Modified or horizontal wheel over gutter is not intercepted'] =
  [{ ctrlKey: true }, { metaKey: true }, { shiftKey: true }, { deltaX: 40 }]
    .every(options => !wheelLine(20, options))
  && scroller.scrollTop === scrollBeforeModified;

// Moving back onto content clears focus cleanly.
content.dispatchEvent(new PointerEvent('pointermove', {
  bubbles: true,
  clientX: content.getBoundingClientRect().left + 20,
  clientY: pointerY,
  pointerType: 'mouse',
}));
await frame();
checks['Moving pointer out of gutter clears hover focus'] =
  !editor.hasAttribute('data-oneview-gutter-hover')
  && focusedDigit() === null
  && content.querySelector('.oneview-gutter-hover-line') === null;

return JSON.stringify(checks);
"""

import Foundation

enum MarkdownDocumentHTML {
    static func shell() throws -> String {
        try cachedShell.get()
    }

    static func failurePage(message: String) -> String {
        let escaped = message
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return "<body style='font:14px -apple-system;padding:72px'>\(escaped)</body>"
    }

    private static let cachedShell = Result { try buildShell() }

    private static func buildShell() throws -> String {
        let marked = try rendererResource("marked.min")
        let diagramRenderer = try rendererResource("mermaid-diagram-renderer.min")
        let documentBridge = try rendererResource("markdown-document-bridge.min")
        let assets = """
        Object.defineProperty(globalThis, "__ImagenRendererAssets", {
          value: Object.freeze({
            beautifulWorkerURL: "imagen-renderer://assets/beautiful-mermaid-worker.min.js",
            markdownLiveEditorURL: "imagen-renderer://assets/markdown-live-editor.min.js",
            officialMermaidURL: "imagen-renderer://assets/mermaid.min.js"
          }),
          configurable: false,
          enumerable: false,
          writable: false
        });
        """

        return """
        <!doctype html>
        <html lang="ru">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy)">
          <style>\(style)</style>
          <script>\(safeInlineScript(marked))</script>
          <script>\(safeInlineScript(assets))</script>
          <script>\(safeInlineScript(diagramRenderer))</script>
        </head>
        <body>
          <div id="document-error" role="alert" aria-live="assertive" hidden></div>
          <article id="document" aria-live="polite"></article>
          <script>\(safeInlineScript(documentBridge))</script>
        </body>
        </html>
        """
    }

    private static func rendererResource(_ name: String) throws -> String {
        let bundledURL = Bundle.main.resourceURL?
            .appendingPathComponent("DocumentRenderer/\(name).js")
        let packageURL = Bundle.module.url(
            forResource: name,
            withExtension: "js",
            subdirectory: "Resources/DocumentRenderer"
        )
        guard let url = bundledURL.flatMap({ FileManager.default.fileExists(atPath: $0.path) ? $0 : nil })
            ?? packageURL
        else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static func safeInlineScript(_ source: String) -> String {
        source.replacingOccurrences(
            of: "</script",
            with: "<\\/script",
            options: [.caseInsensitive]
        )
    }

    private static let contentSecurityPolicy = [
        "default-src 'none'",
        "script-src 'unsafe-inline' imagen-renderer: blob:",
        "worker-src blob:",
        "style-src 'unsafe-inline'",
        "img-src data: blob: imagen-document:",
        "media-src data: blob: imagen-document:",
        "font-src data:",
        "connect-src 'none'",
        "object-src 'none'",
        "frame-src 'none'",
        "form-action 'none'",
        "base-uri 'none'",
    ].joined(separator: "; ")

    private static let style = """
    :root { color-scheme:light dark; --paper:#f7f7f5; --ink:#202124; --muted:#6c7076;
      --line:rgba(30,32,36,.12); --soft:rgba(30,32,36,.055); --accent:#317d98; }
    * { box-sizing:border-box; }
    html,body { min-height:100%; background:var(--paper); }
    body { margin:0; color:var(--ink); font:16px/1.65 -apple-system,BlinkMacSystemFont,
      "SF Pro Text",sans-serif; text-rendering:optimizeLegibility; }
    article { width:var(--imagen-page-width,100%); max-width:none; margin:0; padding:118px 72px 112px; }
    .imagen-block { min-width:0; -webkit-user-select:none; user-select:none; }
    .imagen-block > * { -webkit-user-select:text; user-select:text; }
    #document.is-document-editing > .imagen-block.is-editing { margin-top:0!important; }
    .imagen-block.is-after-live-blank-line > :first-child { margin-top:0!important; }
    .imagen-live-editor-stage { position:relative; min-width:0; }
    .imagen-live-editor-reserve { position:absolute; inset:0; visibility:hidden; pointer-events:none;
      user-select:none; }
    .imagen-live-editor-host { position:relative; min-width:0; }
    .imagen-live-editor-reserve > :first-child { margin:0; }
    .imagen-live-editor-host { min-height:0; outline:0; }
    .imagen-live-editor-host .cm-editor,.imagen-live-editor-host .cm-scroller,
      .imagen-live-editor-host .cm-content,.imagen-live-editor-host .cm-line { height:fit-content!important; }
    .imagen-live-editor-host .cm-scroller { display:block!important; }
    .imagen-live-editor-host .cm-content { width:100%!important; min-height:0!important; flex-grow:1!important; }
    .imagen-live-editor-host .cm-line { min-height:0!important; }
    .imagen-live-editor-host .cm-line.imagen-live-separator-line { height:1.05em!important;
      min-height:1.05em!important; font-size:1rem; line-height:1.05; }
    .imagen-live-editor-host .cm-line.imagen-live-boundary-line { height:0!important;
      min-height:0!important; overflow:hidden; font-size:0; line-height:0; }
    .imagen-live-editor-stage[data-block-type="heading"] .imagen-live-editor-host { min-height:1.15em; }
    .imagen-live-editor-stage[data-block-type="heading"] .cm-content { line-height:1.15; letter-spacing:-.025em;
      font-weight:700; }
    .imagen-live-editor-stage[data-block-type="heading"][data-heading-level="1"] .cm-content { font-size:2.55rem; }
    .imagen-live-editor-stage[data-block-type="heading"][data-heading-level="2"] .cm-content { font-size:1.75rem; }
    .imagen-live-editor-stage[data-block-type="heading"][data-heading-level="3"] .cm-content { font-size:1.3rem; }
    .imagen-live-editor-stage[data-block-type="heading"][data-heading-level="4"] .cm-content { font-size:1.08rem; }
    .imagen-live-editor-stage[data-block-type="heading"][data-heading-level="5"] .cm-content,
      .imagen-live-editor-stage[data-block-type="heading"][data-heading-level="6"] .cm-content { font-size:1rem; }
    .imagen-live-editor-stage[data-block-type="heading"][data-heading-level="2"] .imagen-live-editor-host {
      padding-bottom:.38em; border-bottom:1px solid var(--line); }
    .imagen-live-editor-stage[data-block-type="list"] .cm-line {
      padding-left:2.5em!important; }
    .imagen-live-editor-stage[data-block-type="list"] .cm-line.imagen-live-authored-list-line {
      padding-left:.5em!important; }
    .imagen-live-editor-stage[data-block-type="blockquote"] .imagen-live-editor-host { padding:.35em 0;
      border-left:3px solid color-mix(in srgb,var(--accent),transparent 35%); border-radius:0 10px 10px 0;
      background:var(--soft); color:var(--muted); }
    .imagen-live-editor-stage[data-block-type="blockquote"] .cm-line {
      padding-left:1.2em!important; padding-right:1.2em!important; }
    .imagen-live-editor-stage[data-block-type="blockquote"] .cm-line.imagen-live-authored-quote-line {
      padding-left:0!important; }
    .imagen-live-editor-stage[data-block-type="code"] .imagen-live-editor-host { padding:18px 20px;
      border:1px solid var(--line); border-radius:12px; background:var(--soft);
      font:.9em/1.5 "SFMono-Regular",Menlo,monospace; }
    .imagen-live-editor-stage[data-block-type="table"] .imagen-live-editor-host { padding:12px 14px;
      border:1px solid var(--line); border-radius:12px; background:var(--soft);
      font:.9em/1.5 "SFMono-Regular",Menlo,monospace; }
    h1,h2,h3,h4 { color:var(--ink); line-height:1.15; letter-spacing:-.025em; margin:1.7em 0 .65em; }
    h1 { font-size:2.55rem; margin-top:.25em; }
    h2 { font-size:1.75rem; padding-bottom:.38em; border-bottom:1px solid var(--line); }
    h3 { font-size:1.3rem; }
    p,ul,ol,blockquote,table,pre,.imagen-diagram { margin:1.05em 0; }
    a { color:var(--accent); text-decoration-thickness:1px; text-underline-offset:3px; }
    strong { font-weight:680; }
    hr { border:0; border-top:1px solid var(--line); margin:2.5em 0; }
    blockquote { border-left:3px solid color-mix(in srgb,var(--accent),transparent 35%); margin-left:0;
      padding:.35em 1.2em; color:var(--muted); background:var(--soft); border-radius:0 10px 10px 0; }
    code { font:.9em/1.5 "SFMono-Regular",Menlo,monospace; background:var(--soft); border:1px solid var(--line);
      padding:.12em .36em; border-radius:5px; }
    pre { overflow:auto; padding:18px 20px; border:1px solid var(--line); background:var(--soft); border-radius:12px; }
    pre code { padding:0; border:0; background:transparent; }
    table { width:100%; border-collapse:separate; border-spacing:0; overflow:hidden; border:1px solid var(--line);
      border-radius:12px; }
    th,td { padding:10px 13px; text-align:left; border-bottom:1px solid var(--line); }
    th { background:var(--soft); font-weight:650; }
    tr:last-child td { border-bottom:0; }
    #document img:not(.cm-widgetBuffer),#document video { display:block; max-width:100%; height:auto;
      margin:1.5em auto; border-radius:12px; }
    .imagen-live-editor-host .cm-widgetBuffer { margin:0!important; max-width:none; border-radius:0; }
    .imagen-diagram { min-width:0; }
    #document-error { position:fixed; z-index:10; left:50%; bottom:24px; translate:-50% 0;
      display:flex; align-items:center; gap:12px; max-width:min(720px,calc(100% - 32px)); padding:11px 14px;
      border:1px solid var(--line); border-radius:999px; background:color-mix(in srgb,var(--paper) 88%,transparent);
      color:var(--ink); box-shadow:0 10px 35px rgba(0,0,0,.12); backdrop-filter:blur(18px);
      font-size:13px; }
    #document-error[hidden] { display:none; }
    #document-error button { flex:none; border:1px solid var(--line); border-radius:999px; padding:6px 10px;
      color:var(--ink); background:var(--soft); font:inherit; cursor:pointer; }
    html.imagen-compact-page article { padding:106px 26px 96px; }
    html.imagen-compact-page h1,
    html.imagen-compact-page .imagen-live-editor-stage[data-block-type="heading"][data-heading-level="1"]
      .cm-content { font-size:2rem; }
    html.imagen-compact-page body { font-size:15px; }
    @media (prefers-color-scheme:dark) { :root { --paper:#202124; --ink:#f1f1ef; --muted:#aaadb2;
      --line:rgba(255,255,255,.12); --soft:rgba(255,255,255,.055); --accent:#79bdd4; } }
    """
}

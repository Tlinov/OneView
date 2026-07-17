import Foundation

enum MarkdownDocumentHTML {
    static func render(_ markdown: String) throws -> String {
        let payloadData = try JSONSerialization.data(withJSONObject: ["source": markdown])
        guard let serializedPayload = String(data: payloadData, encoding: .utf8) else {
            throw CocoaError(.formatting)
        }
        let payload = serializedPayload.replacingOccurrences(of: "</", with: "<\\/")
        return try """
        <!doctype html>
        <html lang="ru">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <style>\(style)</style>
          <script>\(rendererScript("marked.min"))</script>
          <script>\(rendererScript("mermaid.min"))</script>
        </head>
        <body><article id="document"></article>
          <script>
            const payload = \(payload);
            const root = document.getElementById('document');
            root.innerHTML = marked.parse(payload.source, {gfm: true, breaks: false});
            root.querySelectorAll('script,iframe,object,embed,link').forEach(node => node.remove());
            root.querySelectorAll('*').forEach(node => {
              [...node.attributes].forEach(attribute => {
                const name = attribute.name.toLowerCase();
                const value = attribute.value.trim().toLowerCase();
                if (name.startsWith('on') || value.startsWith('javascript:')) {
                  node.removeAttribute(attribute.name);
                }
              });
            });
            root.querySelectorAll('pre code.language-mermaid').forEach(code => {
              const diagram = document.createElement('div');
              diagram.className = 'mermaid';
              diagram.textContent = code.textContent;
              code.parentElement.replaceWith(diagram);
            });
            mermaid.initialize({
              startOnLoad: false,
              securityLevel: 'strict',
              theme: matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'neutral',
              fontFamily: '-apple-system, BlinkMacSystemFont, sans-serif'
            });
            mermaid.run({nodes: root.querySelectorAll('.mermaid')});
          </script>
        </body></html>
        """
    }

    private static func rendererScript(_ name: String) throws -> String {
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

    private static let style = """
    :root { color-scheme: light dark; --paper:#f7f7f5; --ink:#202124; --muted:#6c7076;
      --line:rgba(30,32,36,.12); --soft:rgba(30,32,36,.055); --accent:#317d98; }
    * { box-sizing:border-box; }
    html { background:var(--paper); }
    body { margin:0; background:var(--paper); color:var(--ink); font:16px/1.65 -apple-system,
      BlinkMacSystemFont,"SF Pro Text",sans-serif; text-rendering:optimizeLegibility; }
    article { width:min(100%, 940px); margin:0 auto; padding:118px 72px 112px; }
    h1,h2,h3,h4 { color:var(--ink); line-height:1.15; letter-spacing:-.025em; margin:1.7em 0 .65em; }
    h1 { font-size:2.55rem; margin-top:.25em; } h2 { font-size:1.75rem; padding-bottom:.38em;
      border-bottom:1px solid var(--line); } h3 { font-size:1.3rem; }
    p,ul,ol,blockquote,table,pre,.mermaid { margin:1.05em 0; }
    a { color:var(--accent); text-decoration-thickness:1px; text-underline-offset:3px; }
    strong { font-weight:680; } hr { border:0; border-top:1px solid var(--line); margin:2.5em 0; }
    blockquote { border-left:3px solid color-mix(in srgb,var(--accent),transparent 35%); margin-left:0;
      padding:.35em 1.2em; color:var(--muted); background:var(--soft); border-radius:0 10px 10px 0; }
    code { font: .9em/1.5 "SFMono-Regular",Menlo,monospace; background:var(--soft); border:1px solid var(--line);
      padding:.12em .36em; border-radius:5px; }
    pre { overflow:auto; padding:18px 20px; border:1px solid var(--line); background:var(--soft); border-radius:12px; }
    pre code { padding:0; border:0; background:transparent; }
    table { width:100%; border-collapse:separate; border-spacing:0; overflow:hidden; border:1px solid var(--line);
      border-radius:12px; } th,td { padding:10px 13px; text-align:left; border-bottom:1px solid var(--line); }
    th { background:var(--soft); font-weight:650; } tr:last-child td { border-bottom:0; }
    img,video { display:block; max-width:100%; height:auto; margin:1.5em auto; border-radius:12px; }
    .mermaid { overflow:auto; padding:24px; border:1px solid var(--line); background:var(--soft); border-radius:14px; }
    .mermaid svg { display:block; max-width:100%; height:auto; margin:auto; }
    @media (max-width:620px) { article { padding:106px 26px 96px; } h1 { font-size:2rem; } body { font-size:15px; } }
    @media (prefers-color-scheme:dark) { :root { --paper:#202124; --ink:#f1f1ef; --muted:#aaadb2;
      --line:rgba(255,255,255,.12); --soft:rgba(255,255,255,.055); --accent:#79bdd4; } }
    """
}

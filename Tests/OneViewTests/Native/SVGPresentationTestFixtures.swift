import Foundation

func svgFramesMatch(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat = 0.01) -> Bool {
    abs(lhs.minX - rhs.minX) <= tolerance
        && abs(lhs.minY - rhs.minY) <= tolerance
        && abs(lhs.width - rhs.width) <= tolerance
        && abs(lhs.height - rhs.height) <= tolerance
}

struct QuadrantSVGFixture {
    let directory: URL
    let url: URL
    let size: CGSize

    init(size: CGSize) throws {
        self.size = size
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-quadrant-svg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("quadrants.svg")
        try writeQuadrantSVG(to: url, size: size)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

func writeQuadrantSVG(to url: URL, size: CGSize) throws {
    let halfWidth = size.width / 2
    let halfHeight = size.height / 2
    try Data(
        """
        <svg xmlns="http://www.w3.org/2000/svg"
             width="\(size.width)"
             height="\(size.height)"
             viewBox="0 0 \(size.width) \(size.height)">
          <rect width="\(halfWidth)" height="\(halfHeight)" fill="#ff0000"/>
          <rect x="\(halfWidth)" width="\(halfWidth)" height="\(halfHeight)" fill="#00ff00"/>
          <rect y="\(halfHeight)" width="\(halfWidth)" height="\(halfHeight)" fill="#0000ff"/>
          <rect x="\(halfWidth)" y="\(halfHeight)" width="\(halfWidth)" height="\(halfHeight)" fill="#ff00ff"/>
        </svg>
        """.utf8
    ).write(to: url)
}

struct StaticStyledSVGFixture {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-static-svg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("styled.svg")
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="320" height="180" viewBox="0 0 320 180">
              <style>circle { fill: #0a84ff; }</style>
              <circle cx="160" cy="90" r="64"/>
            </svg>
            """.utf8
        ).write(to: url)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

struct VectorDetailSVGFixture {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-vector-detail-svg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("vector-detail.svg")
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="400" height="200" viewBox="0 0 400 200">
              <rect width="400" height="200" fill="white"/>
              <path d="M18 18 L164 178 Q116 94 32 152"
                    fill="none" stroke="#111" stroke-width="0.75"/>
              <path d="M238 164 C268 22 344 24 384 148"
                    fill="none" stroke="#111" stroke-width="0.75"/>
              <circle cx="318" cy="96" r="42.5"
                      fill="none" stroke="#111" stroke-width="0.75"/>
              <line x1="200" y1="28" x2="200" y2="172"
                    stroke="#111" stroke-width="0.75"/>
              <text x="24" y="96" font-family="sans-serif" font-size="8" fill="#111">
                vector detail 0123456789
              </text>
            </svg>
            """.utf8
        ).write(to: url)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

struct RelativeStylesheetSVGFixture {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-relative-svg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("external-style.svg")
        try Data(
            """
            @keyframes move { from { transform: translateX(0); } to { transform: translateX(120px); } }
            #moving { animation: move 1s linear infinite alternate; }
            """.utf8
        ).write(to: directory.appendingPathComponent("style.css"))
        try Data(
            """
            <?xml version="1.0"?>
            <?xml-stylesheet type="text/css" href="style.css"?>
            <svg xmlns="http://www.w3.org/2000/svg" width="320" height="180" viewBox="0 0 320 180">
              <rect id="moving" x="20" y="60" width="80" height="60" fill="#0a84ff"/>
            </svg>
            """.utf8
        ).write(to: url)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

struct ExactSourceSVGFixture {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-exact-svg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("exact.svg")
        try Data("#prepared { fill: rgb(10, 20, 30); }".utf8)
            .write(to: directory.appendingPathComponent("style.css"))
        try Data(
            """
            <?xml version="1.0"?>
            <?xml-stylesheet type="text/css" href="style.css"?>
            <svg xmlns="http://www.w3.org/2000/svg" width="240" height="120">
              <rect id="prepared" width="240" height="120"/>
            </svg>
            """.utf8
        ).write(to: url)
    }

    func replaceDocumentOnDisk() throws {
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="240" height="120">
              <rect id="replacement" width="240" height="120" fill="red"/>
            </svg>
            """.utf8
        ).write(to: url, options: .atomic)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

struct ScriptedSVGFixture {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-scripted-svg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("scripted.svg")
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="240" height="120">
              <script>
                document.documentElement.setAttribute('data-script', 'executed');
                document.documentElement.addEventListener('click', () => {
                  document.documentElement.setAttribute('data-pointer', 'received');
                });
                document.currentScript.remove();
              </script>
              <circle cx="30" cy="60" r="20">
                <animate attributeName="cx" from="30" to="210" dur="1s" repeatCount="indefinite"/>
              </circle>
            </svg>
            """.utf8
        ).write(to: url)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

struct LegacyLinkSVGFixture {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-xlink-svg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("legacy-link.svg")
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg"
                 xmlns:xlink="http://www.w3.org/1999/xlink"
                 width="240" height="120">
              <a id="legacy-link" xlink:href="#target">
                <rect x="10" y="10" width="80" height="40" fill="#0a84ff"/>
              </a>
              <circle id="target" cx="180" cy="60" r="20" fill="#ff375f"/>
            </svg>
            """.utf8
        ).write(to: url)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

struct EmbeddedDocumentSVGFixture {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-embedded-svg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("embedded.svg")
        try Data("#label { color: rgb(17, 101, 203); }".utf8)
            .write(to: directory.appendingPathComponent("style.css"))
        try Data(
            """
            <?xml version="1.0"?>
            <?xml-stylesheet type="text/css" href="style.css"?>
            <svg xmlns="http://www.w3.org/2000/svg"
                 xmlns:xhtml="http://www.w3.org/1999/xhtml"
                 width="320" height="180" viewBox="0 0 320 180">
              <rect width="320" height="180" fill="white"/>
              <foreignObject x="20" y="20" width="280" height="80">
                <xhtml:div id="label">embedded content</xhtml:div>
              </foreignObject>
              <script>
                document.documentElement.setAttribute('data-script', 'executed');
              </script>
            </svg>
            """.utf8
        ).write(to: url)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

struct LiveSVGFixture {
    let directory: URL
    let url: URL

    init(preserveAspectRatio: String? = nil) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-live-svg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("animated.svg")
        let aspect = preserveAspectRatio.map { " preserveAspectRatio=\"\($0)\"" } ?? ""
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="400" height="200" viewBox="0 0 400 200"\(aspect)>
              <style>
                @keyframes slide { from { transform: translateX(0px); } to { transform: translateX(160px); } }
                #css {
                  animation: slide 0.6s linear infinite alternate;
                  transform-box: fill-box;
                  transform-origin: center;
                }
              </style>
              <circle id="smil" cx="40" cy="60" r="20" fill="#ff375f">
                <animate attributeName="cx" from="40" to="360" dur="0.6s" repeatCount="indefinite"/>
              </circle>
              <rect id="css" x="20" y="120" width="60" height="40" fill="#0a84ff"/>
            </svg>
            """.utf8
        ).write(to: url)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

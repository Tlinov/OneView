import Foundation

enum MermaidRendererFixture {
    static let flowOnly = """
    ```mermaid
    flowchart TD
      A[Start] --> B{Decision}
      B -->|Yes| C[Run Flow]
      B -->|No| D[Stop Flow]
      C --> E[Done]
    ```
    """

    static let hybrid = """
    # Hybrid document

    Intro text to prove non-diagram markdown should preserve labels and spacing.

    ```mermaid
    flowchart TD
      A[Start] --> B{Decision}
      B -->|Yes| C[Run Flow]
      B -->|No| D[Stop Flow]
      C --> E[Done]
    ```

    ```mermaid
    gantt
      dateFormat  YYYY-MM-DD
      title       Hybrid sample
      section Section A
      Task A       :a1, 2026-01-01, 2d
      Task B       :a2, after a1, 3d
    ```

    ```mermaid
    flowchart TD
      A[Start] --> B{Decision}
      B -->|Yes| C[Run Flow]
      B -->|No| D[Stop Flow]
      C --> E[Done]
    ```
    """
    static let crossEngineDuplicateIDDocument = """
    # Cross-engine duplicate ID document

    ```mermaid
    flowchart LR
      A[Shared Start] --> B[Shared End]
      B --> C[Shared Done]
    ```

    ```mermaid
    flowchart LR
      accTitle: Force official fallback while preserving shared graph labels
      A[Shared Start] --> B[Shared End]
      B --> C[Shared Done]
    ```
    """
}

extension MermaidRendererFixture {
    static let corpusFlowchart = """
    ```mermaid
    flowchart LR
      subgraph intake [Поток 入力 с длинной подписью для проверки переносов и плотной схемы]
        A[Старт 入力] --> B{Проверить очень длинное условие совместимости Beautiful Mermaid}
        B -->|Да / はい| C[Нормализовать данные и сохранить читаемую подпись]
        B -->|Нет / いいえ| D[Показать официальный путь]
        C --> E[Готово 完了]
        D --> E
      end
      E --> F[Экспорт]
      A --> G[Параллельная ветка]
      G --> E
    ```
    """

    static let corpusState = """
    ```mermaid
    stateDiagram-v2
      state "Ожидание 入力" as Idle
      state "Обработка 長い処理" as Working {
        state "Проверка" as Step
        [*] --> Step
        Step --> [*]
      }
      [*] --> Idle
      Idle --> Working : старт
      Working --> Done : complete
      Done --> [*]
    ```
    """

    static let corpusSequence = """
    ```mermaid
    sequenceDiagram
      participant U as Пользователь
      participant S as Сервис
      U->>S: Запрос с длинной подписью без потери текста
      loop retry
        S-->>U: Ответ 完了
      end
    ```
    """

    static let corpusClass = """
    ```mermaid
    classDiagram
      class Viewer {
        +String title
        +renderDiagram()
      }
      class Renderer
      Viewer --> Renderer : uses
    ```
    """

    static let corpusER = """
    ```mermaid
    erDiagram
      CUSTOMER {
        string name
        string city
      }
      ORDER {
        int id
        string status
      }
      CUSTOMER ||--o{ ORDER : places
    ```
    """

    static let corpusXYChart = """
    ```mermaid
    xychart-beta
      title "Latency p95"
      x-axis [cold, warm, cache]
      y-axis "ms" 0 --> 100
      bar [82, 34, 4]
      line [90, 40, 6]
    ```
    """

    static let corpusGanttFallback = """
    ```mermaid
    gantt
      title Official fallback schedule
      dateFormat YYYY-MM-DD
      section Work
      Task A :a1, 2026-01-01, 1d
      Task B :after a1, 2d
    ```
    """

    static let corpusMindmapFallback = """
    ```mermaid
    mindmap
      root((Документ))
        Branch A
          Child 入力
        Branch B
    ```
    """

    static let corpusUnknownFlowFallback = """
    ```mermaid
    flowchart LR
      accTitle: Official accessibility line
      accDescr: Legal Mermaid metadata that the Beautiful compatibility contract does not consume
      A[Alpha] --> B[Beta]
    ```
    """

    static let corpusStateDescriptionFallback = """
    ```mermaid
    stateDiagram-v2
      [*] --> Idle
      Idle : Критичная подпись состояния 入力 должна сохраниться официальным Mermaid
      Idle --> [*]
    ```
    """

    static let corpusDirectiveFallback = """
    ```mermaid
    %%{init: {"flowchart": {"curve": "basis"}}}%%
    flowchart LR
      A[Directive] --> B[Preserved]
    ```
    """

    static let corpusSequenceRectFallback = """
    ```mermaid
    sequenceDiagram
      participant A as Client
      participant B as Server
      rect rgb(240, 240, 240)
        A->>B: shaded
      end
    ```
    """

    static let compatibilityCorpus = """
    # Diagram compatibility corpus

    Supported Beautiful flowchart with Cyrillic, CJK, subgraph, dense edges and long labels.

    \(corpusFlowchart)

    \(corpusState)

    \(corpusSequence)

    \(corpusClass)

    \(corpusER)

    \(corpusXYChart)

    Unsupported official fallback types:

    \(corpusGanttFallback)

    \(corpusMindmapFallback)

    Supported header with an unknown Beautiful construct must fall back per block:

    \(corpusUnknownFlowFallback)

    State labels and descriptions that Beautiful cannot consume retain official semantics:

    \(corpusStateDescriptionFallback)

    Mermaid directives and sequence background regions retain their official semantics:

    \(corpusDirectiveFallback)

    \(corpusSequenceRectFallback)
    """

    static let compatibilitySources = [
        corpusFlowchart,
        corpusState,
        corpusSequence,
        corpusClass,
        corpusER,
        corpusXYChart,
        corpusGanttFallback,
        corpusMindmapFallback,
        corpusUnknownFlowFallback,
        corpusStateDescriptionFallback,
        corpusDirectiveFallback,
        corpusSequenceRectFallback,
    ].map { block in
        block
            .replacingOccurrences(of: "```mermaid\n", with: "")
            .replacingOccurrences(of: "\n```", with: "")
    }

    static let adversarialCompatibilitySources = [
        """
        classDiagram
          class A {
            A --> B
          }
        """,
        """
        classDiagram
          A <. B
        """,
        """
        erDiagram
          A oo--|| B : invalid
        """,
        """
        erDiagram
          A {
            string name UNKNOWN
          }
        """,
        """
        flowchart LR
          A:::hot --> B
          classDef hot invalid-style-token
        """,
        """
        stateDiagram-v2
          Idle : silently dropped description
        """,
        """
        stateDiagram-v2
          [*] --> Ready
          state "Ready label" as Ready
        """,
        """
        stateDiagram-v2
          state Parent {
            [*] --> Ready
            state "Nested label" as Ready
          }
        """,
        """
        flowchart LR
          A --> B
          end
        """,
    ]

    static let semanticFallbackSources = [
        """
        flowchart LR
          A --> B
          A[Start]
          B[End]
        """,
        """
        sequenceDiagram
          A->>B: hello
          participant A as Alice
        """,
        """
        xychart-beta
          x-axis ["cold", "warm", "cache"]
          bar [1, 2, 3]
        """,
        """
        classDiagram
          class Animal["Pet"]
        """,
        """
        classDiagram
          accTitle: Official
          class Animal
        """,
    ]

    static let semanticFallbackDocument = semanticFallbackSources
        .map { "```mermaid\n\($0)\n```" }
        .joined(separator: "\n\n")
}

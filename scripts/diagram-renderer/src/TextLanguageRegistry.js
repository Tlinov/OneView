import { LanguageDescription, LanguageSupport, StreamLanguage } from "@codemirror/language";

const loaders = Object.freeze({
  bibtex: async () => StreamLanguage.define((await import("./TextStructuredLanguages.js")).bibtex),
  c: async () => (await import("@codemirror/lang-cpp")).cpp(),
  cpp: async () => (await import("@codemirror/lang-cpp")).cpp(),
  css: async () => (await import("@codemirror/lang-css")).css(),
  csv: async () => StreamLanguage.define((await import("./TextStructuredLanguages.js")).delimited(",")),
  go: async () => StreamLanguage.define((await import("@codemirror/legacy-modes/mode/go")).go),
  html: async () => (await import("@codemirror/lang-html")).html(),
  properties: async () => StreamLanguage.define(
    (await import("@codemirror/legacy-modes/mode/properties")).properties
  ),
  java: async () => (await import("@codemirror/lang-java")).java(),
  javascript: async () => (await import("@codemirror/lang-javascript")).javascript(),
  json: async () => (await import("@codemirror/lang-json")).json(),
  jsx: async () => (await import("@codemirror/lang-javascript")).javascript({ jsx: true }),
  kotlin: async () => StreamLanguage.define(
    (await import("@codemirror/legacy-modes/mode/clike")).kotlin
  ),
  latex: async () => StreamLanguage.define(
    (await import("@codemirror/legacy-modes/mode/stex")).stex
  ),
  log: async () => StreamLanguage.define((await import("./TextStructuredLanguages.js")).log),
  lua: async () => StreamLanguage.define((await import("@codemirror/legacy-modes/mode/lua")).lua),
  mermaid: async () => StreamLanguage.define((await import("./TextStructuredLanguages.js")).mermaid),
  php: async () => (await import("@codemirror/lang-php")).php(),
  plist: async () => (await import("@codemirror/lang-xml")).xml(),
  python: async () => (await import("@codemirror/lang-python")).python(),
  ruby: async () => StreamLanguage.define((await import("@codemirror/legacy-modes/mode/ruby")).ruby),
  rust: async () => (await import("@codemirror/lang-rust")).rust(),
  shell: async () => StreamLanguage.define((await import("@codemirror/legacy-modes/mode/shell")).shell),
  sql: async () => (await import("@codemirror/lang-sql")).sql(),
  swift: async () => StreamLanguage.define((await import("@codemirror/legacy-modes/mode/swift")).swift),
  toml: async () => StreamLanguage.define((await import("@codemirror/legacy-modes/mode/toml")).toml),
  typescript: async () => (await import("@codemirror/lang-javascript")).javascript({ typescript: true }),
  tsx: async () => (await import("@codemirror/lang-javascript")).javascript({ jsx: true, typescript: true }),
  tsv: async () => StreamLanguage.define((await import("./TextStructuredLanguages.js")).delimited("\t")),
  xml: async () => (await import("@codemirror/lang-xml")).xml(),
  yaml: async () => (await import("@codemirror/lang-yaml")).yaml(),
});

const aliases = {
  bibtex: ["bib"], cpp: ["c++", "cxx", "cc", "hpp"], c: ["h"], html: ["htm"],
  javascript: ["js", "mjs", "cjs"], kotlin: ["kt", "kts"], latex: ["tex", "ltx", "sty", "cls"],
  mermaid: ["mmd"], properties: ["ini", "cfg"], python: ["py", "python3"],
  ruby: ["rb"], rust: ["rs"], shell: ["sh", "bash", "zsh"], typescript: ["ts"], yaml: ["yml"],
};

export class TextLanguageRegistry {
  constructor() {
    this.loads = new Map();
    this.languages = Object.entries(loaders).map(([name, load]) => LanguageDescription.of({
      name, alias: aliases[name],
      load: async () => {
        this.loads.set(name, (this.loads.get(name) || 0) + 1);
        const support = await load();
        return support instanceof LanguageSupport ? support : new LanguageSupport(support);
      },
    }));
  }

  find(name) {
    return LanguageDescription.matchLanguageName(this.languages, name, false);
  }

  extension(name) {
    return this.find(name)?.load() ?? [];
  }

  inspect() {
    return {
      loadedLanguages: this.languages.filter(language => language.support).map(language => language.name).sort(),
      loads: Object.fromEntries(this.loads),
    };
  }
}

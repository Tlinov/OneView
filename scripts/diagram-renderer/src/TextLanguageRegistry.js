import { StreamLanguage } from "@codemirror/language";

const loaders = Object.freeze({
  c: async () => (await import("@codemirror/lang-cpp")).cpp(),
  cpp: async () => (await import("@codemirror/lang-cpp")).cpp(),
  css: async () => (await import("@codemirror/lang-css")).css(),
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
  lua: async () => StreamLanguage.define((await import("@codemirror/legacy-modes/mode/lua")).lua),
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
  xml: async () => (await import("@codemirror/lang-xml")).xml(),
  yaml: async () => (await import("@codemirror/lang-yaml")).yaml(),
});

export class TextLanguageRegistry {
  constructor() {
    this.cache = new Map();
    this.loads = new Map();
  }

  async extension(language) {
    const loader = loaders[language];
    if (!loader) return [];
    if (!this.cache.has(language)) {
      this.loads.set(language, (this.loads.get(language) || 0) + 1);
      this.cache.set(language, loader().catch((error) => {
        this.cache.delete(language);
        throw error;
      }));
    }
    return this.cache.get(language);
  }

  inspect() {
    return {
      loadedLanguages: [...this.cache.keys()].sort(),
      loads: Object.fromEntries(this.loads),
    };
  }
}

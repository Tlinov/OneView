const ASSET_VERSION = 1;
const GLOBAL_NAME = "ImagenMarkdownLiveEditorAsset";

export class MarkdownLiveEditorLoader {
  constructor(assetURL) {
    if (typeof assetURL !== "string" || assetURL.length === 0) {
      throw new TypeError("Markdown live editor asset URL is required");
    }
    this.assetURL = assetURL;
    this.promise = null;
    this.status = "idle";
    this.requests = 0;
    this.loads = 0;
    this.error = null;
  }

  load() {
    if (!this.promise) {
      this.status = "loading";
      this.error = null;
      this.requests += 1;
      this.promise = this.loadScript().then(() => {
        const asset = globalThis[GLOBAL_NAME];
        if (asset?.version !== ASSET_VERSION || typeof asset.MarkdownLiveEditor !== "function") {
          throw new TypeError(`Unsupported Markdown live editor asset; expected version ${ASSET_VERSION}`);
        }
        this.status = "ready";
        this.loads += 1;
        return asset.MarkdownLiveEditor;
      }).catch((error) => {
        this.status = "failed";
        this.error = errorText(error);
        this.promise = null;
        throw error;
      });
    }
    return this.promise;
  }

  inspect() {
    return {
      version: ASSET_VERSION,
      status: this.status,
      requests: this.requests,
      loads: this.loads,
      error: this.error,
    };
  }

  loadScript() {
    return new Promise((resolve, reject) => {
      const script = document.createElement("script");
      script.src = this.assetURL;
      script.async = true;
      script.addEventListener("load", () => {
        script.remove();
        resolve();
      }, { once: true });
      script.addEventListener("error", () => {
        script.remove();
        reject(new Error("Локальный модуль редактора не загрузился"));
      }, { once: true });
      document.head.append(script);
    });
  }
}

function errorText(error) {
  return error instanceof Error ? error.message : String(error);
}

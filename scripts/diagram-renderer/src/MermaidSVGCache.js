export class SVGCache {
  constructor(limitBytes) {
    this.limitBytes = limitBytes;
    this.entries = new Map();
    this.totalBytes = 0;
    this.hits = 0;
    this.misses = 0;
  }

  get(key) {
    const entry = this.entries.get(key);
    if (!entry) {
      this.misses += 1;
      return null;
    }
    this.entries.delete(key);
    this.entries.set(key, entry);
    this.hits += 1;
    return entry.value;
  }

  set(key, value) {
    const bytes = new TextEncoder().encode(value.svg).byteLength;
    if (bytes > this.limitBytes) return;
    const prior = this.entries.get(key);
    if (prior) {
      this.totalBytes -= prior.bytes;
      this.entries.delete(key);
    }
    this.entries.set(key, { bytes, value });
    this.totalBytes += bytes;
    while (this.totalBytes > this.limitBytes) {
      const oldestKey = this.entries.keys().next().value;
      const oldest = this.entries.get(oldestKey);
      this.entries.delete(oldestKey);
      this.totalBytes -= oldest.bytes;
    }
  }

  inspect() {
    return {
      entries: this.entries.size,
      bytes: this.totalBytes,
      limitBytes: this.limitBytes,
      hits: this.hits,
      misses: this.misses,
    };
  }
}

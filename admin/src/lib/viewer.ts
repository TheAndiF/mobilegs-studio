/**
 * Inject a hierarchical `<base href>` into standalone SuperSplat HTML loaded via
 * `srcDoc`. Without it, `import.meta.url` inside a `blob:` or `about:srcdoc`
 * inline module is non-hierarchical, so PlayCanvas's `registerZstdDecoder()`
 * throws `TypeError: Invalid URL` on `new URL('./zstd-decoder.wasm', import.meta.url)`.
 */
export function prepareViewerHtml(html: string, origin: string): string {
  if (/<base\b/i.test(html)) return html
  let safeOrigin: string
  try {
    const parsed = new URL(origin)
    if (parsed.protocol !== "http:" && parsed.protocol !== "https:") return html
    safeOrigin = parsed.origin
  } catch {
    return html
  }
  const baseTag = `<base href="${safeOrigin}/">`
  if (/<head\b[^>]*>/i.test(html)) {
    return html.replace(/<head\b[^>]*>/i, (match) => `${match}${baseTag}`)
  }
  return `${baseTag}${html}`
}

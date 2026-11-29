// The web renderer's script (Markdown/Resources/markdown/render.js), run in a bare JS context with the vendored
// markdown-it, KaTeX and Prism, the way the WKWebView page loads them.
import { describe, expect, test } from 'bun:test'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import vm from 'node:vm'

const dir = join(import.meta.dir, '..', 'Markdown', 'Resources', 'markdown')

function page() {
  const posted: any[] = []
  const c = { innerHTML: '', getBoundingClientRect: () => ({ height: 42 }) }
  const vars = { textContent: '' }
  const ctx: any = {
    document: { getElementById: (id: string) => (id === 'c' ? c : vars), getElementsByTagName: () => [], currentScript: null, readyState: 'complete', addEventListener() {}, body: {} },
    ResizeObserver: class { observe() {} },
    navigator: { clipboard: { writeText() {} } },
    setTimeout,
  }
  ctx.window = ctx
  ctx.self = ctx
  ctx.webkit = { messageHandlers: { md: { postMessage: (o: any) => posted.push(o) } } }
  vm.createContext(ctx)
  vm.runInContext('window.Prism = { manual: true };', ctx)
  for (const f of ['markdown-it.min.js', 'katex.min.js', 'prism.js', 'render.js']) vm.runInContext(readFileSync(join(dir, f), 'utf8'), ctx, { filename: f })
  const render = (text: string, o: Record<string, unknown> = {}) => {
    ctx.mdRender({ text, css: '', home: '/Users/me', base: '/Users/me/notes', webPictures: true, hidden: [], ...o })
    return c.innerHTML
  }
  return { render, posted, ctx }
}

describe('web renderer', () => {
  test('should draw bold, highlighted code and maths when a reply uses them', () => {
    const html = page().render('**bold**\n\n```swift\nlet x = 1\n```\n\nArea $x^2$')
    expect(html).toContain('<strong>bold</strong>')
    expect(html).toContain('class="token keyword"')
    expect(html).toContain('class="katex"')
  })

  test('should keep money as text when a reply has dollar amounts', () => {
    expect(page().render('It costs $5 and $10.')).not.toContain('katex')
  })

  test('should encode a picture path once when it has accented letters', () => {
    const p = page()
    for (const src of ['/Users/me/café.png', '/Users/me/caf%C3%A9.png']) {
      expect(p.render(`![x](${src})`)).toContain('src="metis-file:///Users/me/caf%C3%A9.png"')
    }
  })

  test('should show a file:// picture when a reply links one', () => {
    expect(page().render('![x](file:///Users/me/a.png)')).toContain('src="metis-file:///Users/me/a.png"')
  })

  test('should fold a picture hidden in the native renderer when its path has accented letters', () => {
    const html = page().render('![x](/Users/me/caf%C3%A9.png)', { hidden: ['/Users/me/café.png'] })
    expect(html).toContain('Picture hidden')
    expect(html).toContain('data-src="/Users/me/café.png"')
  })

  test('should show a web picture as a link when web pictures are off', () => {
    const html = page().render('![cat](https://example.com/cat.png)', { webPictures: false })
    expect(html).not.toContain('<img')
    expect(html).toContain('href="https://example.com/cat.png"')
  })

  test('should not make a javascript: link clickable when a reply contains one', () => {
    expect(page().render('[x](javascript:alert(1))')).not.toContain('href="javascript:')
  })

  test('should post the page height when a reply is drawn', () => {
    const p = page()
    p.render('Hello')
    expect(p.posted.at(-1)).toEqual({ height: 42 })
  })
})

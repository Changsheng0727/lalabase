import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

// The list follows the read of a conversation the lane booked: in the inbox of an
// organisation one GET of the row's redraw, from the list state the page's address names
// now, and only a stream answer is put in place; above the organisations the page's own
// redraw (all-inboxes-live), asked for by an event.

const source = readFileSync(new URL('../../../app/javascript/controllers/inbox_row_refresh_controller.js', import.meta.url), 'utf8')
  .replace(/^import .*\n/gm, '')
  .replace('export default class', 'class InboxRowRefreshController')
const { listActionAddress } = await import('../../../app/javascript/lib/inbox_live.js')
const PAGE = 'http://x.test/org/o/inbox?state_filters%5B%5D=unread&search=Budget&notification=n'

function answer({ ok = true, type = 'basic', contentType = 'text/vnd.turbo-stream.html; charset=utf-8', body = '<turbo-stream action="replace"></turbo-stream>' } = {}) {
  return { ok, type, headers: { get: () => contentType }, text: async () => body }
}

function build(response, { arrived = [], list = { dataset: {} } } = {}) {
  const fetched = []
  const rendered = []
  const dispatched = []
  const window = { Turbo: { StreamActions: { replace() { rendered.push(this.html) } } }, location: { href: PAGE } }
  const fetch = async (url, options) => { fetched.push({ url, options }); if (response instanceof Error) throw response; return response }
  const document = {
    getElementById: (id) => (id === 'inbox_master_list' ? list : { id, arrived: arrived.includes(id) }),
    importNode: (stream) => stream,
    createElement: () => ({
      set innerHTML(html) { this.content = { querySelectorAll: () => [{ action: html.match(/action="(.*?)"/)?.[1], html }] } }
    })
  }
  const arrivedByItself = (post) => Boolean(post?.arrived)
  const Controller = runInNewContext(`${source}\nInboxRowRefreshController`, {
    Controller: class {}, window, fetch, String, document, arrivedByItself, listActionAddress, AbortController
  })
  const controller = new Controller()
  controller.urlValue = '/org/o/inbox/n/row?state_filters%5B%5D=read'
  controller.hasUrlValue = true
  controller.element = { isConnected: true }
  controller.dispatch = (name) => dispatched.push(name)
  return { controller, fetched, rendered, dispatched, Controller, window, document, list }
}

test('asks once for the redraw as a stream, following no redirect, and puts it in place', async () => {
  const { controller, fetched, rendered, dispatched } = build(answer())
  await controller.refresh()

  assert.equal(fetched.length, 1)
  assert.equal(fetched[0].options.redirect, 'manual')
  assert.equal(fetched[0].options.headers.Accept, 'text/vnd.turbo-stream.html')
  assert.deepEqual(rendered, ['<turbo-stream action="replace"></turbo-stream>'])
  assert.deepEqual(dispatched, [])
})

// Review of PR 308 (finding 4): the answer redraws the list, so it has to read the list
// the page shows now (a search typed after the lane opened), with the pages the endless
// scroll loaded, not the state the lane was opened with.
test('asks with the list state the page\'s address names now, on the row\'s path', async () => {
  const { controller, fetched } = build(answer(), { list: { dataset: { neoEndlessScrollFirstPageValue: '1', neoEndlessScrollPageValue: '3' } } })
  await controller.refresh()

  const address = new URL(fetched[0].url)
  assert.equal(address.pathname, '/org/o/inbox/n/row')
  assert.deepEqual(address.searchParams.getAll('state_filters[]'), ['unread'])
  assert.equal(address.searchParams.get('search'), 'Budget')
  assert.equal(address.searchParams.get('through_page'), '3')
  assert.equal(address.searchParams.has('notification'), false)
})

// Review of PR 308 (finding 3): above the organisations the row stayed bold until a click
// on "Aktualisieren". The page's own redraw follows the read there, after the same rule.
test('without an address asks the page for its redraw, after the reader\'s own read only', async () => {
  const above = build(answer(), { arrived: ['conversation_post_p2'] })
  above.controller.urlValue = ''
  above.controller.hasUrlValue = false

  await above.controller.refresh({ detail: { id: 'p1' } })
  assert.deepEqual(above.dispatched, ['redraw'])
  assert.deepEqual(above.fetched, [])

  await above.controller.refresh({ detail: { id: 'p2' } })
  assert.deepEqual(above.dispatched, ['redraw'])
})

test('puts nothing in place for a refusal, a redirect, another format or a lost network', async () => {
  for (const response of [answer({ ok: false }), answer({ ok: false, type: 'opaqueredirect' }), answer({ contentType: 'text/html' }), new Error('offline')]) {
    const { controller, rendered } = build(response)
    await controller.refresh()
    assert.deepEqual(rendered, [])
  }
})

test('asks nothing after the read of a message that arrived by itself, and asks after the reader\'s own', async () => {
  const live = build(answer(), { arrived: ['conversation_post_p2'] })
  await live.controller.refresh({ detail: { id: 'p2' } })
  assert.deepEqual(live.fetched, [])

  const own = build(answer(), { arrived: ['conversation_post_p2'] })
  await own.controller.refresh({ detail: { id: 'p1' } })
  assert.equal(own.fetched.length, 1)
})


function deferred() {
  let resolve
  const promise = new Promise((done) => { resolve = done })
  return { promise, resolve }
}

test('disconnect aborts an outstanding refresh and its eventual answer is ignored', async () => {
  const held = deferred()
  const f = build(held.promise)
  const pending = f.controller.refresh()
  f.controller.disconnect()
  assert.equal(f.fetched[0].options.signal.aborted, true)
  held.resolve(answer())
  await pending
  assert.deepEqual(f.rendered, [])
})

test('a delayed response body cannot overwrite a changed lane, list or filter', async () => {
  for (const change of [
    (f) => { f.controller.element.isConnected = false },
    (f) => { f.window.location.href = PAGE + '&type=conversation' },
    (f) => { f.document.getElementById = () => ({ dataset: {} }) },
    (f) => { f.controller.urlValue = '/org/o/inbox/other/row' }
  ]) {
    const held = deferred()
    const read = deferred()
    const f = build({ ...answer(), text: () => { read.resolve(); return held.promise } })
    const pending = f.controller.refresh()
    await read.promise
    change(f)
    held.resolve('<turbo-stream action="replace"></turbo-stream>')
    await pending
    assert.deepEqual(f.rendered, [])
  }
})

test('retries the read refresh with the expanded range when scrolling loads another page', async () => {
  for (const stage of ['response', 'body']) {
    const held = deferred()
    const read = deferred()
    const response = stage === 'response' ? held.promise : { ...answer(), text: () => { read.resolve(); return held.promise } }
    const f = build(response, { list: { dataset: { neoEndlessScrollFirstPageValue: '1', neoEndlessScrollPageValue: '1' } } })
    const pending = f.controller.refresh()
    if (stage === 'body') await read.promise
    f.list.dataset.neoEndlessScrollPageValue = '2'
    held.resolve(stage === 'response' ? answer() : '<turbo-stream action="replace"></turbo-stream>')
    await pending

    assert.equal(f.fetched.length, 2)
    assert.equal(new URL(f.fetched[0].url).searchParams.get('through_page'), '1')
    assert.equal(new URL(f.fetched[1].url).searchParams.get('through_page'), '2')
    assert.equal(f.rendered.length, 1, 'only the answer for both pages updates the read state')
    assert.equal(f.controller.request, null)
  }
})

test('a newer read supersedes an older refresh even when the context stays the same', async () => {
  const held = deferred()
  const f = build(held.promise)
  const first = f.controller.refresh()
  const second = f.controller.refresh()
  assert.equal(f.fetched[0].options.signal.aborted, true)
  held.resolve(answer())
  await Promise.all([first, second])
  assert.equal(f.rendered.length, 1)
})

test('rejects a response batch with non-replacement actions', async () => {
  const f = build(answer({ body: '<turbo-stream action="append"></turbo-stream>' }))
  await f.controller.refresh()
  assert.deepEqual(f.rendered, [])
})

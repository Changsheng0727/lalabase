import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

// The row of a conversation follows the read the lane booked: one GET of the row's
// address, and only a stream answer is put in place.

const source = readFileSync(new URL('../../../app/javascript/controllers/inbox_row_refresh_controller.js', import.meta.url), 'utf8')
  .replace(/^import .*\n/gm, '')
  .replace('export default class', 'class InboxRowRefreshController')

function answer({ ok = true, type = 'basic', contentType = 'text/vnd.turbo-stream.html; charset=utf-8', body = '<turbo-stream></turbo-stream>' } = {}) {
  return { ok, type, headers: { get: () => contentType }, text: async () => body }
}

function build(response, { arrived = [] } = {}) {
  const fetched = []
  const rendered = []
  const window = { Turbo: { renderStreamMessage: (stream) => rendered.push(stream) } }
  const fetch = async (url, options) => { fetched.push({ url, options }); if (response instanceof Error) throw response; return response }
  const document = { getElementById: (id) => ({ id, arrived: arrived.includes(id) }) }
  const arrivedByItself = (post) => Boolean(post?.arrived)
  const Controller = runInNewContext(`${source}\nInboxRowRefreshController`, {
    Controller: class {}, window, fetch, String, document, arrivedByItself
  })
  const controller = new Controller()
  controller.urlValue = '/org/o/inbox/n/row?state_filters%5B%5D=unread'
  return { controller, fetched, rendered, Controller }
}

test('asks once for the row as a stream, following no redirect, and puts it in place', async () => {
  const { controller, fetched, rendered } = build(answer())
  await controller.refresh()

  assert.equal(fetched.length, 1)
  assert.equal(fetched[0].url, '/org/o/inbox/n/row?state_filters%5B%5D=unread')
  assert.equal(fetched[0].options.redirect, 'manual')
  assert.equal(fetched[0].options.headers.Accept, 'text/vnd.turbo-stream.html')
  assert.deepEqual(rendered, ['<turbo-stream></turbo-stream>'])
})

test('puts nothing in place for a refusal, a redirect, another format or a lost network', async () => {
  for (const response of [answer({ ok: false }), answer({ ok: false, type: 'opaqueredirect' }), answer({ contentType: 'text/html' }), new Error('offline')]) {
    const { controller, rendered } = build(response)
    await controller.refresh()
    assert.deepEqual(rendered, [])
  }
})

test('asks nothing without an address', async () => {
  const { controller, fetched } = build(answer())
  controller.urlValue = ''
  await controller.refresh()
  assert.deepEqual(fetched, [])
})

test('asks nothing after the read of a message that arrived by itself, and asks after the reader\'s own', async () => {
  const live = build(answer(), { arrived: ['conversation_post_p2'] })
  await live.controller.refresh({ detail: { id: 'p2' } })
  assert.deepEqual(live.fetched, [])

  const own = build(answer(), { arrived: ['conversation_post_p2'] })
  await own.controller.refresh({ detail: { id: 'p1' } })
  assert.equal(own.fetched.length, 1)
})

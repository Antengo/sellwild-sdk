import React from 'react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { act, create, type ReactTestRenderer } from 'react-test-renderer'
import * as core from '@sellwild/sdk-core'
import type { SdkEvent, SellwildConfig, SellwildListing } from '@sellwild/sdk-core'
import { useSellwildListings, type UseSellwildListingsOptions, type UseSellwildListingsResult } from '../src/useSellwildListings'
import { emitAppState } from './stubs/react-native'
import { appConfig, listingsResponse, sellwildConfig } from './factories'
import { expectValid } from './support/schemas'
import { recordFailures, takeFailureEvents } from './support/failures'

recordFailures()

afterEach(() => {
  vi.useRealTimers()
})

// The hook loads through core's loadSellwildFeed. Each test uses its own URL
// so no two share a request.
let urls = 0
const configWithOwnUrl = (): SellwildConfig =>
  sellwildConfig({ listingsUrl: `https://cache.sellwild.com/listings-hook-${++urls}` })

interface Probe {
  tree: ReactTestRenderer
  /** The hook's latest result. */
  current(): UseSellwildListingsResult
  /** Every result the hook rendered, in order. */
  history: UseSellwildListingsResult[]
  rerender(config: SellwildConfig): Promise<void>
}

async function flush(): Promise<void> {
  await act(async () => {
    await new Promise((resolve) => setTimeout(resolve, 0))
  })
}

async function mount(config: SellwildConfig, options: UseSellwildListingsOptions = {}): Promise<Probe> {
  const history: UseSellwildListingsResult[] = []
  function HookProbe({ config: c }: { config: SellwildConfig }) {
    history.push(useSellwildListings(c, options))
    return null
  }
  let tree: ReactTestRenderer | undefined
  await act(async () => {
    tree = create(<HookProbe config={config} />)
  })
  return {
    tree: tree!,
    current: () => history[history.length - 1],
    history,
    rerender: async (next) => {
      await act(() => Promise.resolve(tree!.update(<HookProbe config={next} />)))
    },
  }
}

const okResponse = () => {
  const body = listingsResponse()
  expectValid('listings-response', body)
  return new Response(JSON.stringify(body), { status: 200 })
}

describe('useSellwildListings', () => {
  it('starts loading, then holds the listings and the cache config', async () => {
    vi.stubGlobal('fetch', vi.fn(() => Promise.resolve(okResponse())))
    const probe = await mount(configWithOwnUrl())
    await flush()

    expect(probe.history[0]).toMatchObject({ loading: true, listings: [], error: null, config: {} })
    const body = listingsResponse()
    expect(probe.current()).toMatchObject({ loading: false, error: null, config: body.result.config ?? {} })
    expect(probe.current().listings).toHaveLength(body.result.rs.length)

    act(() => probe.tree.unmount())
  })

  it('refresh() clears the cache and fetches again', async () => {
    const fetchMock = vi.fn(() => Promise.resolve(okResponse()))
    vi.stubGlobal('fetch', fetchMock)
    const probe = await mount(configWithOwnUrl())
    await flush()
    expect(fetchMock).toHaveBeenCalledOnce()

    const seen = probe.history.length
    await act(() => Promise.resolve(probe.current().refresh()))
    await flush()

    // Loading again while the second fetch runs.
    expect(probe.history.slice(seen).some((r) => r.loading)).toBe(true)
    expect(fetchMock).toHaveBeenCalledTimes(2)
    expect(probe.current()).toMatchObject({ loading: false, error: null })

    act(() => probe.tree.unmount())
  })

  it('fetches again when the listings URL changes, and not for another config change', async () => {
    const fetchMock = vi.fn(() => Promise.resolve(okResponse()))
    vi.stubGlobal('fetch', fetchMock)
    const config = configWithOwnUrl()
    const probe = await mount(config)
    await flush()

    await probe.rerender({ ...config, title: 'Deals' })
    await flush()
    expect(fetchMock).toHaveBeenCalledOnce()

    await probe.rerender(configWithOwnUrl())
    await flush()
    expect(fetchMock).toHaveBeenCalledTimes(2)

    act(() => probe.tree.unmount())
  })

  it('unmounting mid-load touches no state, and nothing is reported', async () => {
    let answer: ((r: Response) => void) | undefined
    vi.stubGlobal('fetch', vi.fn(() => new Promise<Response>((resolve) => { answer = resolve })))
    const sink = vi.fn()
    const probe = await mount(configWithOwnUrl(), { sink })
    const before = probe.current()

    act(() => probe.tree.unmount())
    await act(() => Promise.resolve(answer!(okResponse())))
    await flush()

    expect(probe.current()).toBe(before)
    // Asking for the load sent the view. The late load's session is finished
    // at once: no card was drawn, so nothing else.
    expect(sink.mock.calls.map(([e]) => (e as SdkEvent).event)).toEqual(['view'])
    expect(takeFailureEvents()).toEqual([])
  })

  it('drops a response that arrives after unmount', async () => {
    let resolve: ((r: Response) => void) | undefined
    vi.stubGlobal('fetch', vi.fn(() => new Promise<Response>((r) => { resolve = r })))
    const probe = await mount(configWithOwnUrl())
    const before = probe.current()

    act(() => probe.tree.unmount())
    await act(() => Promise.resolve(resolve!(okResponse())))
    await flush()

    expect(probe.current()).toBe(before)
  })

  it('ignores a load for the old URL that fails after the URL changed', async () => {
    let failOld: ((response: Response) => void) | undefined
    let answerNew: ((response: Response) => void) | undefined
    vi.stubGlobal(
      'fetch',
      vi
        .fn()
        .mockImplementationOnce(() => new Promise<Response>((resolve) => { failOld = resolve }))
        .mockImplementationOnce(() => new Promise<Response>((resolve) => { answerNew = resolve })),
    )
    const probe = await mount(configWithOwnUrl())
    await probe.rerender(configWithOwnUrl())

    await act(() => Promise.resolve(failOld!(new Response('gone', { status: 404 }))))
    await flush()
    // The new load is still running, with no error from the old one.
    expect(probe.current()).toMatchObject({ loading: true, error: null, listings: [] })

    await act(() => Promise.resolve(answerNew!(okResponse())))
    await flush()
    expect(probe.current()).toMatchObject({ loading: false, error: null })
    expect(probe.current().listings).toHaveLength(listingsResponse().result.rs.length)
    // Core reports the old request's failure once; the hook adds nothing.
    expect(takeFailureEvents().map((e) => e.action)).toEqual(['listings.fetch.http'])

    act(() => probe.tree.unmount())
  })

  it('a load that fails sets error; core reports the failed request once', async () => {
    vi.stubGlobal('fetch', vi.fn(() => Promise.resolve(new Response('gone', { status: 404 }))))
    const probe = await mount(configWithOwnUrl())
    await flush()

    expect(probe.current()).toMatchObject({ loading: false, listings: [] })
    expect(probe.current().error).toBeInstanceOf(Error)
    expect(takeFailureEvents().map((e) => [e.action, e.attributes.httpStatus])).toEqual([['listings.fetch.http', '404']])

    act(() => probe.tree.unmount())
  })

  it('hands a rejected load to the host as an error, not reported again', async () => {
    const spy = vi.spyOn(core, 'loadSellwildFeed').mockRejectedValueOnce('boom').mockRejectedValueOnce(new TypeError('bad'))
    const probe = await mount(configWithOwnUrl())
    await flush()
    expect(probe.current().error?.message).toBe('boom')
    await act(() => Promise.resolve(probe.current().refresh()))
    await flush()
    expect(probe.current().error).toBeInstanceOf(TypeError)
    expect(takeFailureEvents()).toEqual([])
    spy.mockRestore()
    act(() => probe.tree.unmount())
  })
})

it('a load that rejects after unmount sets no error', async () => {
  let reject: ((e: unknown) => void) | undefined
  const spy = vi.spyOn(core, 'loadSellwildFeed').mockReturnValueOnce(new Promise((_resolve, r) => { reject = r }))
  const probe = await mount(configWithOwnUrl())
  const before = probe.current()
  act(() => probe.tree.unmount())
  await act(() => Promise.resolve(reject!(new Error('late'))))
  await flush()
  expect(probe.current()).toBe(before)
  spy.mockRestore()
})

describe('useSellwildListings: taps, links and views', () => {
  const loaded = async (sink = vi.fn()) => {
    vi.stubGlobal('fetch', vi.fn(() => Promise.resolve(okResponse())))
    const probe = await mount(configWithOwnUrl(), { sink })
    return { probe, sink, events: () => sink.mock.calls.map(([e]) => (e as SdkEvent).event) }
  }

  it('before the load: product links, no look, reports and taps do nothing', async () => {
    vi.stubGlobal('fetch', vi.fn(() => new Promise<Response>(() => {})))
    const sink = vi.fn()
    const probe = await mount(configWithOwnUrl(), { sink })
    const r = probe.current()
    const card = { id: 9 } as unknown as SellwildListing
    expect(r.urlFor(card)).toBe('https://sellwild.com/product/9')
    expect(r.onListingTap(card)).toBe('https://sellwild.com/product/9')
    expect(r.cardLook(card)).toEqual({ carLook: false, place: null })
    r.reportVisibility(card, 1)
    r.onViewableItemsChanged({ viewableItems: [], changed: [{ item: card, isViewable: true }] })
    emitAppState('background')
    expect(r.session).toBeNull()
    expect(r.uid).toBeNull()
    // Only the view, sent when the load was asked for.
    expect(sink.mock.calls.map(([e]) => (e as SdkEvent).event)).toEqual(['view'])
    act(() => probe.tree.unmount())
  })

  it('after the load: the session links, counts a tap and draws a card', async () => {
    const { probe, events } = await loaded()
    await flush()
    const r = probe.current()
    const card = r.listings[0]
    expect(r.session).not.toBeNull()
    expect(r.uid).toMatch(/^[0-9a-f-]{36}$/)
    expect(r.urlFor(card)).toBe(r.session!.urlFor(card))
    expect(r.onListingTap(card)).toBe(r.session!.urlFor(card))
    expect(r.cardLook(card)).toEqual(r.session!.look(card))
    expect(events().filter((e) => e.startsWith('click'))).toHaveLength(1)
    act(() => probe.tree.unmount())
  })

  it('sends one view per mounted hook, across a refresh and another listings URL', async () => {
    const { probe, sink } = await loaded()
    await flush()
    await act(() => Promise.resolve(probe.current().refresh()))
    await flush()
    await probe.rerender(configWithOwnUrl())
    await flush()
    const views = () => sink.mock.calls.map(([e]) => e as SdkEvent).filter((e) => e.event === 'view')
    expect(views()).toEqual([{ event: 'view', attributes: { surface: 'feed', view_id: expect.stringMatching(/^[0-9a-f-]{36}$/) as string, code: configWithOwnUrl().partnerCode } }])

    // Another mounted hook is another surface.
    const other = await mount(configWithOwnUrl(), { sink })
    await flush()
    expect(new Set(views().map((e) => e.attributes?.view_id)).size).toBe(2)
    act(() => other.tree.unmount())
    act(() => probe.tree.unmount())
  })

  it('the remote config\'s linkRules reach the taps: a dealer listing opens its tagged link and sends the rule\'s click event', async () => {
    vi.stubGlobal('fetch', vi.fn(() => Promise.resolve(okResponse())))
    const sink = vi.fn()
    const config = sellwildConfig({ listingsUrl: `https://cache.sellwild.com/listings-hook-${++urls}` }, appConfig({}, 'link-rules'))
    const probe = await mount(config, { sink })
    await flush()
    const r = probe.current()
    const dealer = r.listings.find((l) => String(l.dataSourceId) === '31')!
    expect(r.onListingTap(dealer)).toMatch(/^https:\/\/autos\.dealer\.example\/\?ad=[^&]+&.*&tag=fixture$/)
    expect(sink.mock.calls.map(([e]) => (e as SdkEvent).event)).toContain('clickDealer')
    act(() => probe.tree.unmount())
  })

  it('a card in view for a second turns viewable on the tick timer, and the timer stops', async () => {
    // Before the load, so the session reads the fake clock.
    vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval', 'Date'] })
    const { probe, events } = await loaded()
    await flush()
    const r = probe.current()
    const [a, b] = r.listings
    act(() => {
      r.reportVisibility(a, 1)
      // A second report while the timer runs starts no other timer.
      r.reportVisibility(String(b.id), 1)
    })
    expect(r.session!.viewability.pending()).toBe(true)
    expect(events()).toContain('view')
    act(() => { vi.advanceTimersByTime(1300) })
    expect(r.session!.viewability.pending()).toBe(false)
    expect(vi.getTimerCount()).toBe(0)
    act(() => probe.tree.unmount())
    const feedView = events().indexOf('feedView')
    expect(feedView).toBeGreaterThanOrEqual(0)
  })

  it('FlatList changes report each item with an id; one out of view clears its wait', async () => {
    vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval', 'Date'] })
    const { probe } = await loaded()
    await flush()
    const r = probe.current()
    const [a] = r.listings
    act(() => r.onViewableItemsChanged({ viewableItems: [], changed: [{ item: a, isViewable: true }, { item: null, isViewable: true }, { item: { title: 'no id' }, isViewable: true }, { item: 'x', isViewable: true }] }))
    expect(r.session!.viewability.pending()).toBe(true)
    act(() => r.onViewableItemsChanged({ viewableItems: [], changed: [{ item: a, isViewable: false }] }))
    expect(r.session!.viewability.pending()).toBe(false)
    expect(vi.getTimerCount()).toBe(0)
    act(() => r.onViewableItemsChanged({ viewableItems: [] } as unknown as Parameters<UseSellwildListingsResult['onViewableItemsChanged']>[0]))
    act(() => probe.tree.unmount())
  })

  it('the app in the background stops the timer; back in front it counts again; other states change nothing', async () => {
    vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval', 'Date'] })
    const { probe } = await loaded()
    await flush()
    const r = probe.current()
    const [a] = r.listings
    act(() => r.reportVisibility(a, 1))
    expect(vi.getTimerCount()).toBe(1)
    act(() => emitAppState('inactive'))
    expect(vi.getTimerCount()).toBe(1)
    act(() => emitAppState('background'))
    expect(vi.getTimerCount()).toBe(0)
    act(() => emitAppState('active'))
    act(() => r.reportVisibility(a, 1))
    expect(r.session!.viewability.pending()).toBe(true)
    act(() => { vi.advanceTimersByTime(1300) })
    expect(r.session!.viewability.pending()).toBe(false)
    act(() => probe.tree.unmount())
  })
})

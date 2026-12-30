import React from 'react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { act, create, type ReactTestRenderer } from 'react-test-renderer'
import * as core from '@sellwild/sdk-core'
import type { SdkEvent, SellwildConfig, SellwildListing } from '@sellwild/sdk-core'
import { useSellwildListings, type UseSellwildListingsOptions, type UseSellwildListingsResult } from '../src/useSellwildListings'
import { NativeModules, Platform, emitAppState } from './stubs/react-native'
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

  it('puts the reader id on sellwild.com links only when the native SDK says it may', async () => {
    vi.stubGlobal('fetch', vi.fn(() => Promise.resolve(okResponse())))
    for (const answer of [true, false]) {
      NativeModules.SellwildRNModule!.mayLinkInstallId = vi.fn(() => Promise.resolve(answer))
      const probe = await mount(configWithOwnUrl())
      await flush()
      const link = probe.current().urlFor({ id: 'x9', title: 'A lamp' } as SellwildListing)
      expect(link).toContain('https://sellwild.com/product/x9')
      expect(link.includes('sw_wuid=')).toBe(answer)
      act(() => probe.tree.unmount())
    }
    delete NativeModules.SellwildRNModule!.mayLinkInstallId
  })

  it('on Android, where Image draws no AVIF, reads the WebP feed', async () => {
    Platform.OS = 'android'
    const fetchMock = vi.fn((_url: string) => Promise.resolve(okResponse()))
    vi.stubGlobal('fetch', fetchMock)
    const probe = await mount(sellwildConfig({ listingsUrl: 'https://cache.sellwild.com/listings-img-data-sm-avif-example' }))
    await flush()

    expect(fetchMock.mock.calls.map(([url]) => url)).toEqual(['https://cache.sellwild.com/listings-img-data-sm-example'])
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
    // Asking for the load sent the view, and the load was dropped: nothing else.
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
        // Last: the events sent on unmount.
        .fn(() => Promise.resolve(new Response()))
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
    // The old request was dropped, so its failure is nobody's news.
    expect(takeFailureEvents()).toEqual([])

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
    // A listing with no id is not counted, now or on the way back.
    act(() => r.reportVisibility({ title: 'no id' } as unknown as SellwildListing, 1))
    act(() => emitAppState('active'))
    expect(r.session!.viewability.pending()).toBe(false)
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

// A load that replaces another, and a reader who leaves and comes back.
describe('useSellwildListings: sessions, the background and later settings', () => {
  const FEED = 'https://cache.sellwild.com/listings-hook-steps'
  type Loaded = Awaited<ReturnType<core.FeedFetcher>>

  const feed = (...ids: string[]): Loaded => ({
    kind: 'body',
    text: JSON.stringify({ result: { rs: ids.map((id) => ({ id, title: `item ${id}` })) } }),
    headers: {},
  })
  const gone: Loaded = { kind: 'http', status: 404 }

  /** A fetcher whose every call waits for answer(). */
  function heldFetcher() {
    const waiting: Array<(r: Loaded) => void> = []
    let calls = 0
    const fetcher = (): Promise<Loaded> => {
      calls++
      return new Promise((resolve) => { waiting.push(resolve) })
    }
    const answer = async (r: Loaded) => {
      await act(() => Promise.resolve(waiting.shift()!(r)))
      await flush()
    }
    return { fetcher, answer, calls: () => calls }
  }

  const config = (remote: Record<string, unknown> = {}): SellwildConfig => ({ ...sellwildConfig({ listingsUrl: FEED }), remote })

  /** The hook with its first load done. */
  async function started(first: Loaded = feed('1', '2'), remote: Record<string, unknown> = {}) {
    const sink = vi.fn<(e: SdkEvent) => void>()
    const net = heldFetcher()
    const probe = await mount(config(remote), { sink, fetcher: net.fetcher })
    await net.answer(first)
    const named = (name: string) => sink.mock.calls.map(([e]) => e).filter((e) => e.event === name)
    const refresh = async () => {
      await act(() => Promise.resolve(probe.current().refresh()))
      await flush()
    }
    return { probe, net, named, refresh }
  }

  const fakeClock = () => vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval', 'Date'] })
  const wait = (ms: number) => act(() => { vi.advanceTimersByTime(ms) })
  const show = (probe: Probe, item: SellwildListing, isViewable = true) =>
    act(() => probe.current().onViewableItemsChanged({ viewableItems: [], changed: [{ item, isViewable }] }))

  /**
   * A mounted FlatList, as React Native's ViewabilityHelper and FlatList
   * report: only rows that changed, newly shown ones first; with numColumns a
   * row is keyed by all its items and reported item by item. One that
   * unmounts says nothing; a new one starts with nothing shown.
   */
  function flatList(probe: Probe, numColumns = 1) {
    let rows = new Map<string, string[]>()
    const tokens = (from: Map<string, string[]>, keep: (key: string) => boolean, isViewable: boolean) =>
      [...from].filter(([key]) => keep(key)).flatMap(([, ids]) => ids.map((id) => ({
        item: probe.current().listings.find((l) => l.id === id) ?? { id },
        isViewable,
      })))
    return (...onScreen: string[]) => {
      const next = new Map<string, string[]>()
      for (let i = 0; i < onScreen.length; i += numColumns) {
        const row = onScreen.slice(i, i + numColumns)
        next.set(row.join(':'), row)
      }
      const prev = rows
      const changed = [...tokens(next, (key) => !prev.has(key), true), ...tokens(prev, (key) => !next.has(key), false)]
      rows = next
      if (changed.length) act(() => probe.current().onViewableItemsChanged({ viewableItems: tokens(next, () => true, true), changed }))
    }
  }
  const viewable = (probe: Probe, ...ids: string[]) => ids.filter((id) => probe.current().session!.viewability.isViewable(id))

  it('a host that hides its list while loading: only what the new list shows counts for the new load', async () => {
    fakeClock()
    const all = ['1', '2', '20', '21']
    const { probe, net, refresh } = await started(feed(...all))
    flatList(probe)('20', '21')
    await refresh()
    await net.answer(feed(...all))
    wait(100)
    // The new list starts at the top; the old one never said 20 and 21 left.
    const list = flatList(probe)
    list('1', '2')
    wait(1300)
    expect(viewable(probe, ...all)).toEqual(['1', '2'])
    // Later reports are changes only, and drop nothing still on screen.
    list('2', '20')
    wait(1300)
    expect(viewable(probe, ...all)).toEqual(['1', '2', '20'])
    act(() => probe.tree.unmount())
  })

  it('a list hidden for a refresh that fails, or that ends in the background, brings back only what it shows again', async () => {
    fakeClock()
    const all = ['1', '2', '20']
    const { probe, net, refresh } = await started(feed(...all))
    flatList(probe)('20')
    await refresh()
    await net.answer(gone)
    expect(takeFailureEvents().map((e) => e.action)).toEqual(['listings.fetch.http'])
    flatList(probe)('1')
    wait(1300)
    expect(viewable(probe, ...all)).toEqual(['1'])

    await refresh()
    act(() => emitAppState('background'))
    await net.answer(feed(...all))
    flatList(probe)('2')
    act(() => emitAppState('active'))
    wait(1300)
    expect(viewable(probe, ...all)).toEqual(['2'])
    act(() => probe.tree.unmount())
  })

  it('a list that stayed on screen keeps the cards it still shows after a refresh, when others change', async () => {
    fakeClock()
    const { probe, net, refresh } = await started(feed('1', '2', '3'))
    const list = flatList(probe)
    list('1', '2')
    await refresh()
    await net.answer(feed('1', '2', '3'))
    wait(500)
    list('2', '3')
    wait(600)
    // 2 was in view all along: its second did not start over.
    expect(viewable(probe, '1', '2', '3')).toEqual(['2'])
    wait(700)
    expect(viewable(probe, '1', '2', '3')).toEqual(['2', '3'])
    act(() => probe.tree.unmount())
  })

  it('two lists on screen: a report from one drops no card of the other', async () => {
    fakeClock()
    const { probe } = await started(feed('1', '2', '3'))
    flatList(probe)('1')
    const second = flatList(probe)
    second('2')
    second('3')
    act(() => emitAppState('background'))
    act(() => emitAppState('active'))
    wait(1300)
    expect(viewable(probe, '1', '2', '3')).toEqual(['1', '3'])
    act(() => probe.tree.unmount())
  })

  it('with numColumns, a card that moves to another row stays on screen for the new load', async () => {
    fakeClock()
    const { probe, net, refresh } = await started(feed('1', '2', '3', '4'))
    const list = flatList(probe, 2)
    list('1', '2')
    await refresh()
    await net.answer(feed('1', '3', '2', '4'))
    list('1', '3')
    wait(1300)
    expect(viewable(probe, '1', '2', '3')).toEqual(['1', '3'])
    act(() => probe.tree.unmount())
  })

  it('a refresh keeps the last session until the new load succeeds: taps still carry the partner and count, and its feedView goes once', async () => {
    const { probe, net, named, refresh } = await started()
    const old = probe.current().session!
    const [card] = probe.current().listings

    await refresh()
    expect(net.calls()).toBe(2)
    expect(probe.current().loading).toBe(true)
    expect(probe.current().session).toBe(old)
    expect(probe.current().onListingTap(card)).toContain(`?p=${config().partnerCode}&`)
    expect(probe.current().urlFor(card)).toBe(old.urlFor(card))
    expect(named('click').map((e) => e.label)).toEqual(['1'])
    act(() => old.cardViewable(card))
    expect(named('feedView')).toEqual([])

    await net.answer(feed('3'))
    expect(probe.current().session).not.toBe(old)
    expect(named('feedView').map((e) => e.attributes?.pf_fk)).toEqual(['1'])

    act(() => probe.tree.unmount())
    expect(named('feedView')).toHaveLength(1)
  })

  it('a refresh that fails keeps the old session, which still sends one feedView', async () => {
    const { probe, net, named, refresh } = await started()
    const old = probe.current().session!
    const [card] = probe.current().listings
    act(() => old.cardViewable(card))

    await refresh()
    await net.answer(gone)
    expect(takeFailureEvents().map((e) => e.action)).toEqual(['listings.fetch.http'])
    expect(probe.current().error).toBeInstanceOf(Error)
    expect(probe.current().session).toBe(old)
    expect(probe.current().onListingTap(card)).toBe(old.urlFor(card))
    expect(named('feedView')).toEqual([])

    act(() => probe.tree.unmount())
    expect(named('feedView').map((e) => e.attributes?.pf_fk)).toEqual(['1'])
  })

  it('a card waiting out its second when a refresh starts still counts', async () => {
    fakeClock()
    const { probe, refresh } = await started()
    const old = probe.current().session!
    show(probe, probe.current().listings[0])
    await refresh()
    wait(1300)
    expect(old.viewability.isViewable('1')).toBe(true)
    act(() => probe.tree.unmount())
    expect(vi.getTimerCount()).toBe(0)
  })

  it('a card on screen before and after a refresh counts for the new load too; one the new load lacks does not', async () => {
    fakeClock()
    const { probe, net, named, refresh } = await started()
    const [one, two] = probe.current().listings
    show(probe, one)
    show(probe, two)
    await refresh()
    // FlatList says nothing here: the same card is still on screen.
    await net.answer(feed('9', '2'))
    const s = probe.current().session!
    wait(1300)
    expect(s.viewability.isViewable('2')).toBe(true)
    expect(s.viewability.isViewable('1')).toBe(false)
    act(() => probe.tree.unmount())
    expect(named('feedView')).toHaveLength(1)
  })

  it.each([
    ['slices', { SLICES: true }],
    ['a share of the readers in the slices', { SLICES_SHARE: 50 }],
    ['sports', { LOCALIZED_LISTINGS: { baseUrl: 'https://cache.example.com/', urlTemplate: 'sports-img-data-sm-{state}.json', frequency: 10 } }],
    ['cars', { LOCAL_CAR_LANES: [{ lane: 'examplecars', percent: 10 }] }],
    ['link rules', { linkRules: appConfig({}, 'link-rules').linkRules }],
  ])('a config that arrives later with %s loads again; a new object with the same content does not', async (_name, remote) => {
    const { probe, net } = await started()
    await probe.rerender(config({}))
    await flush()
    expect(net.calls()).toBe(1)

    await probe.rerender(config(remote))
    await flush()
    expect(net.calls()).toBe(2)

    for (let i = 0; i < 3; i++) await probe.rerender(config(JSON.parse(JSON.stringify(remote)) as Record<string, unknown>))
    await flush()
    expect(net.calls()).toBe(2)
    act(() => probe.tree.unmount())
  })

  it('a local localizedListings loads again when its content changes, and not for a copy', async () => {
    const { probe, net } = await started()
    const local = (frequency: number) => ({ ...config(), localizedListings: { baseUrl: 'https://cache.example.com/', urlTemplate: 'x-{state}.json', frequency } })
    await probe.rerender(local(10))
    await flush()
    expect(net.calls()).toBe(2)
    await probe.rerender(local(10))
    await flush()
    expect(net.calls()).toBe(2)
    await probe.rerender(local(20))
    await flush()
    expect(net.calls()).toBe(3)
    act(() => probe.tree.unmount())
  })

  it('a changed slug or bhTag is on the next link and click at once, with no new load, also when it changed while a load ran', async () => {
    const sink = vi.fn<(e: SdkEvent) => void>()
    const net = heldFetcher()
    const shop: Loaded = { kind: 'body', text: JSON.stringify({ result: { rs: [{ id: '1', title: 'one', url: 'https://other.example/item/1' }] } }), headers: {} }
    const withTag = (bhTag: string, slug: string, remote = {}) => ({ ...config(remote), bhTag, slug })
    const probe = await mount(withTag('bh-1', 'app-1'), { sink, fetcher: net.fetcher })
    await probe.rerender(withTag('bh-2', 'app-2'))
    await net.answer(shop)
    const [card] = probe.current().listings
    expect(probe.current().urlFor(card)).toBe('https://other.example/item/1?tag=bh-2')

    // A remote config that brought the tag is no reason to load either.
    await probe.rerender(withTag('bh-3', 'app-3', { BH_TAG: 'bh-3' }))
    await flush()
    expect(probe.current().urlFor(card)).toBe('https://other.example/item/1?tag=bh-3')
    expect(probe.current().session!.urlFor(card)).toBe('https://other.example/item/1?tag=bh-3')
    probe.current().onListingTap(card)
    const [click] = sink.mock.calls.map(([e]) => e).filter((e) => e.event === 'click')
    expect(click.attributes?.widgetName).toBe('app-3')
    expect(net.calls()).toBe(1)
    act(() => probe.tree.unmount())
  })

  it('back from the background, the cards still on screen count again without a new report', async () => {
    fakeClock()
    const { probe, named } = await started(feed('1', '2', '3'))
    const s = probe.current().session!
    const [one, two] = probe.current().listings
    show(probe, one)
    show(probe, two)
    act(() => probe.current().reportVisibility('3', 0.7))
    wait(500)
    act(() => emitAppState('background'))
    // Nothing counted yet, so nothing sent: this load can still send its feedView.
    expect(named('feedView')).toEqual([])
    // It left the screen while the app was away.
    show(probe, two, false)
    wait(5000)
    expect(vi.getTimerCount()).toBe(0)

    act(() => emitAppState('active'))
    wait(750)
    // A full second in view starts over.
    expect(s.viewability.isViewable('1')).toBe(false)
    wait(500)
    expect(['1', '2', '3'].map((id) => s.viewability.isViewable(id))).toEqual([true, false, true])
    expect(vi.getTimerCount()).toBe(0)
    act(() => emitAppState('background'))
    expect(named('feedView')).toHaveLength(1)
    act(() => probe.tree.unmount())
    expect(named('feedView')).toHaveLength(1)
  })

  it('a load that ends in the background counts nothing until the app is back', async () => {
    fakeClock()
    const { probe, net, refresh } = await started()
    show(probe, probe.current().listings[0])
    await refresh()
    act(() => emitAppState('background'))
    await net.answer(feed('1'))
    const s = probe.current().session!
    wait(5000)
    expect(s.viewability.isViewable('1')).toBe(false)
    act(() => emitAppState('active'))
    wait(1300)
    expect(s.viewability.isViewable('1')).toBe(true)
    act(() => probe.tree.unmount())
  })

  it('back from the background before the first load, nothing happens', async () => {
    const { fetcher } = heldFetcher()
    const probe = await mount(config(), { sink: vi.fn(), fetcher })
    act(() => emitAppState('background'))
    act(() => emitAppState('active'))
    expect(probe.current()).toMatchObject({ loading: true, session: null })
    act(() => probe.tree.unmount())
  })

  describe('the reader\'s local listings', () => {
    const LANE = 'https://cache.sellwild.com/vehicles/examplecars'
    const cars = { LOCAL_CAR_LANES: [{ lane: 'examplecars', percent: 50 }] }

    /** A server whose answers wait for give(url); a request's abort is kept. */
    function server() {
      const waiting = new Map<string, (r: Loaded) => void>()
      const aborted: string[] = []
      const fetcher: core.FeedFetcher = (url, _ms, _noCache, signal) => {
        signal?.addEventListener('abort', () => aborted.push(url))
        return new Promise((resolve) => { waiting.set(url, resolve) })
      }
      const give = async (url: string, r: Loaded) => {
        await act(() => Promise.resolve(waiting.get(url)!(r)))
        await flush()
      }
      const giveCars = async (...ids: string[]) => {
        await give(`${LANE}/states/tx.json`, { kind: 'body', text: JSON.stringify({ v: 1, lane: 'examplecars', state: 'tx', slices: ['car-a'] }), headers: {} })
        await give(`${LANE}/s/car-a.json`, feed(...ids))
      }
      return { fetcher, give, giveCars, take: (url: string) => waiting.get(url)!, aborted }
    }

    async function withCars() {
      const sink = vi.fn<(e: SdkEvent) => void>()
      const net = server()
      const probe = await mount({ ...config(cars), geo: { state: 'TX' } }, { sink, fetcher: net.fetcher })
      const shown = () => probe.current().listings.map((l) => String(l.id))
      const lists = () => new Set(probe.history.map((r) => r.listings)).size - 1
      const feedViews = () => sink.mock.calls.map(([e]) => e).filter((e) => e.event === 'feedView')
      return { probe, net, shown, lists, feedViews }
    }

    it('come in a second list, with every card the reader has seen in its place, and count once drawn', async () => {
      fakeClock()
      const { probe, net, shown, lists, feedViews } = await withCars()
      await net.give(FEED, feed('1', '2', '3', '4'))
      expect(probe.current().loading).toBe(false)
      expect(shown()).toEqual(['1', '2', '3', '4'])
      const list = flatList(probe)
      list('1', '2')
      await net.giveCars('c0', 'c1')
      expect(shown()).toEqual(['1', '2', 'c0', 'c1', '3', '4'])
      expect(lists()).toBe(2)
      list('2', 'c0')
      wait(1300)
      expect(probe.current().session!.viewability.isViewable('c0')).toBe(true)
      act(() => probe.tree.unmount())
      expect(feedViews().map((e) => [e.attributes?.pf_cf, e.attributes?.pf_cs, e.attributes?.pf_ids])).toEqual([['car-a', '1', '2']])
    })

    it('are dropped with the list: after an unmount nothing is set, sent or still asked for', async () => {
      const { probe, net, feedViews } = await withCars()
      await net.give(FEED, feed('1', '2'))
      const before = probe.current()
      act(() => probe.tree.unmount())
      expect(net.aborted).toEqual([`${LANE}/states/tx.json`])
      net.take(`${LANE}/states/tx.json`)(gone)
      await flush()
      expect(probe.current()).toBe(before)
      expect(feedViews()).toEqual([])
    })

    it('still come while a refresh runs, and never once the new load is shown', async () => {
      const { probe, net, shown } = await withCars()
      await net.give(FEED, feed('1', '2'))
      await act(() => Promise.resolve(probe.current().refresh()))
      await flush()
      await net.giveCars('c0')
      expect(shown()).toEqual(['1', 'c0', '2'])
      expect(probe.current().loading).toBe(true)

      await net.give(FEED, feed('7', '8'))
      expect(shown()).toEqual(['7', '8'])
      await act(() => Promise.resolve(probe.current().refresh()))
      await flush()
      const manifest = net.take(`${LANE}/states/tx.json`)
      await net.give(FEED, feed('9'))
      expect(net.aborted).toContain(`${LANE}/states/tx.json`)
      manifest(gone)
      await flush()
      expect(shown()).toEqual(['9'])
      act(() => probe.tree.unmount())
    })
  })

  it('a load replaced before it was shown has its request dropped and sends no feedView', async () => {
    const sink = vi.fn<(e: SdkEvent) => void>()
    const signals: core.FeedSignal[] = []
    const answers: Array<(r: Loaded) => void> = []
    const fetcher: core.FeedFetcher = (_url, _ms, _noCache, signal) => {
      signals.push(signal!)
      return new Promise((resolve) => { answers.push(resolve) })
    }
    const probe = await mount({ ...config({ SLICES: true }) }, { sink, fetcher })
    await act(() => Promise.resolve(probe.current().refresh()))
    await flush()
    expect(signals.map((s) => s.aborted)).toEqual([true, false])
    await act(() => Promise.resolve(answers[0](gone)))
    await flush()
    expect(probe.current()).toMatchObject({ loading: true, error: null, session: null })
    act(() => probe.tree.unmount())
    expect(signals.map((s) => s.aborted)).toEqual([true, true])
    await flush()
    expect(sink.mock.calls.map(([e]) => e.event)).toEqual(['view'])
    expect(takeFailureEvents()).toEqual([])
  })

  it('a refresh() from the app\'s own effect as the cards land keeps loading true', async () => {
    const net = heldFetcher()
    const history: UseSellwildListingsResult[] = []
    function Host() {
      const r = useSellwildListings(hostConfig, { fetcher: net.fetcher, sink: hostSink })
      history.push(r)
      const { listings, refresh } = r
      React.useEffect(() => { if (listings.length === 1) refresh() }, [listings, refresh])
      return null
    }
    const hostConfig = config()
    const hostSink = vi.fn()
    let tree: ReactTestRenderer | undefined
    await act(() => Promise.resolve(void (tree = create(<Host />))))
    await net.answer(feed('1'))
    expect(net.calls()).toBe(2)
    expect(history[history.length - 1].loading).toBe(true)
    await net.answer(feed('1', '2'))
    expect(history[history.length - 1]).toMatchObject({ loading: false })
    act(() => tree!.unmount())
  })

  it('two lists mounted together have one reader id, kept in storage once', async () => {
    const items = new Map<string, string>()
    const setItem = vi.fn((key: string, value: string) => { items.set(key, value); return Promise.resolve() })
    const storage = { getItem: (key: string) => Promise.resolve(items.get(key) ?? null), setItem }
    const options = { storage, sink: vi.fn(), fetcher: () => Promise.resolve(feed('1')) }
    const settings = config()
    let uids: Array<string | null> = []
    function TwoLists() {
      uids = [useSellwildListings(settings, options).uid, useSellwildListings(settings, options).uid]
      return null
    }
    let tree: ReactTestRenderer | undefined
    await act(() => Promise.resolve(void (tree = create(<TwoLists />))))
    await flush()
    expect(uids[0]).toMatch(/^[0-9a-f-]{36}$/)
    expect(uids[1]).toBe(uids[0])
    expect(setItem.mock.calls).toEqual([['_sw_uid', uids[0]]])
    act(() => tree!.unmount())
  })

  describe('with the SDK\'s own events queue', () => {
    /** The names of the events POSTed so far. */
    function recordPosts() {
      const posted: string[] = []
      vi.stubGlobal('fetch', vi.fn((url: string, init: RequestInit) => {
        expect(url).toBe(core.EVENTS_URL)
        posted.push(...(JSON.parse(init.body as string) as SdkEvent[]).map((e) => e.event))
        return Promise.resolve(new Response())
      }))
      return posted
    }

    async function loadedWithQueue() {
      const posted = recordPosts()
      core.eventQueue.flush()
      posted.length = 0
      const net = heldFetcher()
      const probe = await mount(config(), { fetcher: net.fetcher })
      await net.answer(feed('1'))
      return { probe, posted, net }
    }

    it('a tap that opens the browser sends its click as the app goes to the background', async () => {
      const { probe, posted } = await loadedWithQueue()
      act(() => { probe.current().onListingTap(probe.current().listings[0]) })
      act(() => probe.current().session!.cardViewable('1'))
      expect(posted).toEqual([])
      act(() => emitAppState('background'))
      expect(posted).toEqual(['view', 'click', 'feedView'])
      act(() => probe.tree.unmount())
    })

    it('unmounting sends what is waiting', async () => {
      const { probe, posted } = await loadedWithQueue()
      act(() => { probe.current().onListingTap(probe.current().listings[0]) })
      act(() => probe.current().session!.cardViewable('1'))
      act(() => probe.tree.unmount())
      expect(posted).toEqual(['view', 'click', 'feedView'])
    })

    it('a load that ends in the background sends the old load\'s feedView at once', async () => {
      const { probe, posted, net } = await loadedWithQueue()
      await act(() => Promise.resolve(probe.current().refresh()))
      act(() => emitAppState('background'))
      expect(posted).toEqual(['view'])
      // A card counted after the app left, before the new load took over.
      act(() => probe.current().session!.cardViewable('1'))
      await net.answer(feed('2'))
      expect(posted).toEqual(['view', 'feedView'])
      act(() => probe.tree.unmount())
    })
  })
})

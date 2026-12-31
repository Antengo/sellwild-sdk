// The feed on a device that cannot draw AVIF (spec/FEED-PARITY.md, Words 6),
// against spec/webp-files.json, which every platform's tests read.

import { describe, expect, it, vi } from 'vitest'
import type { FeedFetcher, FetchResult } from '../src'
import { sdk } from './support/feed'

interface Case { in: string, out: string }
const table = Object.values(import.meta.glob<{ files: Case[], carPhotos: Case[] }>('../../spec/webp-files.json', { eager: true, import: 'default' }))[0]

const CARS = 'https://cache.sellwild.com/vehicles/examplecars/s/examplecars-tx-1.json'
const answering = (result: FetchResult) => vi.fn<FeedFetcher>(() => Promise.resolve(result))

describe('webpFileUrl', () => {
  it.each(table.files)('$in', (c) => expect(sdk.webpFileUrl(c.in)).toBe(c.out))
})

describe('webpCarPhotos', () => {
  it.each(table.carPhotos)('$in', (c) => {
    const file = (url: string) => JSON.stringify({ result: { rs: [{ photos: [{ url }] }, { photos: [{ url }] }] } })
    expect(sdk.webpCarPhotos(file(c.in))).toBe(file(c.out))
  })
})

describe('webpFetcher', () => {
  it('asks for the WebP copy, with the same deadline, cache rule and signal', async () => {
    const inner = answering({ kind: 'http', status: 404 })
    const signal = new sdk.FeedDrop()
    expect(await sdk.webpFetcher(inner)(CARS, 1000, true, signal)).toEqual({ kind: 'http', status: 404 })
    expect(inner).toHaveBeenCalledWith('https://cache.sellwild.com/vehicles/examplecars/s/examplecars-tx-1-webp.json', 1000, true, signal)
  })

  it("swaps a car file's photos and keeps its headers; another file's text is as it came", async () => {
    const body: FetchResult = { kind: 'body', text: `["${table.carPhotos[0].in}"]`, headers: { a: 'b' } }
    expect(await sdk.webpFetcher(answering(body))(CARS, 1000, false)).toEqual({ ...body, text: `["${table.carPhotos[0].out}"]` })
    expect(await sdk.webpFetcher(answering(body))('https://cache.sellwild.com/listings-img-data-sm-avif', 1000, false)).toBe(body)
  })
})

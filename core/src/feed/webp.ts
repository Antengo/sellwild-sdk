// The feed on a device that cannot draw AVIF (spec/FEED-PARITY.md, Words 6):
// each file is asked for as its WebP copy, and a car photo as its own.

import type { FeedFetcher } from './fetch'

/** A listings feed or pub slice with AVIF photos; the WebP one has the same name without `-avif`. */
const AVIF_FEED = /(\/listings-img-data-sm|\/slices\/[^/?#]+?)-avif(?=[-.?#]|$)/
/** A numbered or state file of cars or sports. */
const STATE_FILE = /((?:sports|vehicles)-img-data-sm)-(?!webp-)/
/** A car or sports slice. */
const STATE_SLICE = /(\/(?:sports-slices|vehicles\/[^/?#]+)\/s\/(?![^/?#]*-webp\.json)[^/?#]+)\.json/
/** A car photo as a file names it: on the bucket. */
const CAR_PHOTO = /https:\/\/sellwild-sports-cache\.s3\.us-east-1\.amazonaws\.com\/(vehicles\/photos\/[\w-]+)\.avif/g

/** The WebP copy of a listings file; any other address as it is. */
export function webpFileUrl (url: string): string {
  return url.replace(AVIF_FEED, '$1').replace(STATE_FILE, '$1-webp-').replace(STATE_SLICE, '$1-webp.json')
}

/** `text`, a car file, with each photo's WebP copy, read through the CDN. */
export function webpCarPhotos (text: string): string {
  return text.replace(CAR_PHOTO, 'https://cache.sellwild.com/$1.webp')
}

/** `fetcher`, for a device that cannot draw AVIF. What fails is reported under the address the feed asked for. */
export function webpFetcher (fetcher: FeedFetcher): FeedFetcher {
  return async (url, timeoutMs, noCache, signal) => {
    const result = await fetcher(webpFileUrl(url), timeoutMs, noCache, signal)
    return result.kind === 'body' && url.includes('/vehicles/') ? { ...result, text: webpCarPhotos(result.text) } : result
  }
}

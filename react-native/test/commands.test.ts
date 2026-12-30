import { afterEach, describe, expect, it, vi } from 'vitest'
import { clearRemoteConfigCache, type SellwildEid } from '@sellwild/sdk-core'
import { configure, mayLinkInstallId, missingNativeCommand, prewarm, setExternalUserIds, setGeo } from '../src/commands'
import { toNativeConfig } from '../src/nativeConfig'
import { appConfig, eidBlob, rnGeo, rnNativeConfig, sellwildConfig, bridged } from './factories'
import { expectValid } from './support/schemas'
import { countLogFailureCallsIn, freshModulesRecording, recordFailures, takeFailureEvents } from './support/failures'
import { NativeModules } from './stubs/react-native'

recordFailures()

const eids = () => eidBlob() as unknown as SellwildEid[]

describe('missingNativeCommand', () => {
  const fn = () => undefined
  it.each([
    ['no module', undefined, 'SellwildRNModule is not linked, so setGeo does nothing'],
    ['a null module', null, 'SellwildRNModule is not linked, so setGeo does nothing'],
    ['a module that is not an object', 'SellwildRNModule', 'SellwildRNModule is not linked, so setGeo does nothing'],
    ['a module without the method', {}, 'SellwildRNModule has no setGeo (an older native SDK), so it does nothing'],
    ['a method that is not a function', { setGeo: true }, 'SellwildRNModule has no setGeo (an older native SDK), so it does nothing'],
    ['the method', { setGeo: fn }, null],
  ])('%s', (_name, module, reason) => {
    expect(missingNativeCommand(module, 'setGeo')).toBe(reason)
  })
})

describe('the native commands, with the native module linked', () => {
  it('setGeo sends the geo, and {} to clear it', () => {
    const module = NativeModules.SellwildRNModule!
    const geo = rnGeo({ lat: 40.7, lon: -74 })
    expectValid('rn-native-config', geo, undefined, '/$defs/geo')
    setGeo(geo)
    setGeo(null)

    expect(module.setGeo.mock.calls).toEqual([[geo], [{}]])
    // Called as a method of the module, as before.
    expect(module.setGeo.mock.contexts[0]).toBe(module)
  })

  it('setExternalUserIds sends the eids, and [] for none', () => {
    const blob = eids()
    expectValid('eid-blob', blob)
    setExternalUserIds(blob)
    setExternalUserIds(undefined as unknown as SellwildEid[])

    expect(NativeModules.SellwildRNModule!.setExternalUserIds.mock.calls).toEqual([[blob], [[]]])
  })

  it('prewarm sends the native config', () => {
    const config = sellwildConfig()
    prewarm(config)

    const [[sent]] = NativeModules.SellwildRNModule!.prewarm.mock.calls
    expect(sent).toEqual(toNativeConfig(config))
    expect(bridged(sent)).toEqual(rnNativeConfig())
  })

  it('reports nothing', () => {
    setGeo(null)
    setExternalUserIds([])
    prewarm(sellwildConfig())
    expect(takeFailureEvents()).toEqual([])
  })
})

describe('configure', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
    clearRemoteConfigCache()
  })

  it('returns the CDN config and pre-warms the native ad stack with it', async () => {
    const raw = appConfig({ GAM: '/1/from-cdn', TITLE: 'From CDN' })
    expectValid('app-config', raw)
    const fetched: string[] = []
    vi.stubGlobal('fetch', vi.fn((url: string) => {
      fetched.push(url)
      return Promise.resolve(new Response(JSON.stringify(raw)))
    }))

    const config = await configure('acme', 'acme-acme', { overrides: { appBundleId: 'com.example.acme.android' } })

    expect(fetched).toEqual(['https://widget.sellwild.com/app/acme/acme-acme.json'])
    expect(config).toMatchObject({ partnerCode: 'acme', slug: 'acme-acme', gamTag: '/1/from-cdn', appBundleId: 'com.example.acme.android' })
    const calls = NativeModules.SellwildRNModule!.prewarm.mock.calls
    expect(calls).toHaveLength(1)
    expect(calls[0][0]).toEqual(toNativeConfig(config))
    expect(takeFailureEvents()).toEqual([])
  })
})

describe('mayLinkInstallId', () => {
  it('gives the native answer, and no when the native SDK does not say', async () => {
    const module = NativeModules.SellwildRNModule!
    for (const answer of [true, false]) {
      module.mayLinkInstallId = vi.fn(() => Promise.resolve(answer))
      expect(await mayLinkInstallId()).toBe(answer)
      expect(module.mayLinkInstallId.mock.contexts[0]).toBe(module)
    }
    delete module.mayLinkInstallId
    expect(await mayLinkInstallId()).toBe(false)
  })
})

describe('configure, with a native SDK that finds the config', () => {
  const PLACE = ['acme', 'acme-acme'] as const

  /** commands.ts loaded against a module that answers with `json`. */
  async function withNativeConfig(json: string | null) {
    const module = NativeModules.SellwildRNModule!
    module.remoteConfigJson = vi.fn(() => Promise.resolve(json))
    module.clearRemoteConfigCache = vi.fn()
    const fetchMock = vi.fn()
    vi.stubGlobal('fetch', fetchMock)
    const core = await freshModulesRecording()
    const commands = await import('../src/commands')
    return { module, core, commands, fetchMock }
  }

  afterEach(() => {
    vi.unstubAllGlobals()
  })

  it('takes the config from the native SDK, passes the options and downloads nothing', async () => {
    const { module, commands, fetchMock } = await withNativeConfig(JSON.stringify(appConfig({ TITLE: 'From native' })))

    const config = await commands.configure(...PLACE, { timeout: 900, useCachedConfigFirst: true })
    await commands.configure(...PLACE)

    expect(config.title).toBe('From native')
    expect(module.remoteConfigJson!.mock.calls).toEqual([[...PLACE, 900, true], [...PLACE, 5000, false]])
    // Called as a method of the module.
    expect(module.remoteConfigJson!.mock.contexts[0]).toBe(module)
    expect(module.prewarm).toHaveBeenCalledTimes(2)
    expect(fetchMock).not.toHaveBeenCalled()
  })

  it('uses the defaults when the native SDK has none, and leaves the report to it', async () => {
    const { commands, fetchMock } = await withNativeConfig(null)
    await expect(commands.configure(...PLACE)).resolves.toMatchObject({ partnerCode: 'acme', slug: 'acme-acme' })
    expect(fetchMock).not.toHaveBeenCalled()
    expect(takeFailureEvents()).toEqual([])
  })

  it('clearRemoteConfigCache reaches the native SDK, and one without it is left alone', async () => {
    const { module, core } = await withNativeConfig(null)
    core.clearRemoteConfigCache()
    expect(module.clearRemoteConfigCache).toHaveBeenCalledOnce()
    delete module.clearRemoteConfigCache
    expect(() => core.clearRemoteConfigCache()).not.toThrow()
  })
})

describe('the native commands, without the native module', () => {
  it('stay no-ops and report bridge.native_module.missing once per command', async () => {
    NativeModules.SellwildRNModule = undefined
    const core = await freshModulesRecording()
    const commands = await import('../src/commands')

    const counts = await countLogFailureCallsIn(core, () => {
      for (let i = 0; i < 3; i++) {
        commands.setGeo(null)
        commands.setExternalUserIds([])
        commands.prewarm(sellwildConfig())
      }
    })

    expect(counts).toEqual({ 'bridge.native_module.missing': 3 })
    const events = takeFailureEvents()
    expect(events.map((e) => [e.label, e.attributes.severity, e.attributes.msg])).toEqual([
      ['bridge', 'warn', 'SellwildRNModule is not linked, so setGeo does nothing'],
      ['bridge', 'warn', 'SellwildRNModule is not linked, so setExternalUserIds does nothing'],
      ['bridge', 'warn', 'SellwildRNModule is not linked, so prewarm does nothing'],
    ])
    for (const event of events) expectValid('client-failure-event', event, 'native-module-missing')
  })

  it('report a method an older native module lacks, and still call the ones it has', async () => {
    const module = NativeModules.SellwildRNModule!
    delete (module as { prewarm?: unknown }).prewarm
    const core = await freshModulesRecording()
    const commands = await import('../src/commands')

    const counts = await countLogFailureCallsIn(core, () => {
      commands.prewarm(sellwildConfig())
      commands.prewarm(sellwildConfig())
      commands.setGeo(null)
    })

    expect(counts).toEqual({ 'bridge.native_module.missing': 1 })
    expect(takeFailureEvents().map((e) => e.attributes.msg)).toEqual([
      'SellwildRNModule has no prewarm (an older native SDK), so it does nothing',
    ])
    expect(module.setGeo).toHaveBeenCalledWith({})
  })
})

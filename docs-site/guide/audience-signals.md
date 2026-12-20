# Audience signals

Two optional calls add what your app knows about the user to every ad request: user IDs and location. Demand partners bid more when they can recognise the user or know where they are. Ads work without them.

## User IDs: `setExternalUserIds`

Use this if your app already gets IDs from an identity provider, for example an ID built from a signed-in user's hashed email.

- Only pass IDs you have the user's consent to use for advertising.
- Call it on every launch, after `configure` and before the first ad loads. IDs aren't saved between launches.
- Call it again when the IDs change, for example after sign-in.
- Pass an empty list to clear them, for example on sign-out.

Each ID has a `source` (the provider's domain) and one or more values. Each value has an `id`, an `atype`, and an optional `ext` dictionary if your provider asks for one:

| `atype` | Meaning |
|---|---|
| `1` | Cookie or web ID |
| `2` | In-app device ID |
| `3` | Person-based ID (from a signed-in user) |

::: code-group

```swift [iOS]
import SellwildSDK

SellwildPrebidMobile.setExternalUserIds([
    SellwildEid(
        source: "example-id-provider.com",
        uids: [SellwildEidUID(id: "ID_FROM_YOUR_PROVIDER", atype: 3)]
    )
])

// On sign-out
SellwildPrebidMobile.setExternalUserIds([])
```

```kotlin [Android]
import com.sellwild.sdk.SellwildEid
import com.sellwild.sdk.SellwildEidUid
import com.sellwild.sdk.SellwildPrebidMobile

SellwildPrebidMobile.setExternalUserIds(
    listOf(
        SellwildEid(
            source = "example-id-provider.com",
            uids = listOf(SellwildEidUid(id = "ID_FROM_YOUR_PROVIDER", atype = 3))
        )
    )
)

// On sign-out
SellwildPrebidMobile.setExternalUserIds(emptyList())
```

```ts [React Native]
import { setExternalUserIds } from '@sellwild/react-native-sdk'

setExternalUserIds([
  {
    source: 'example-id-provider.com',
    uids: [{ id: 'ID_FROM_YOUR_PROVIDER', atype: 3 }],
  },
])

// On sign-out
setExternalUserIds([])
```

:::

Types: iOS `SellwildEid(source:uids:)` and `SellwildEidUID(id:atype:ext:)`; Android `SellwildEid(source, uids)` and `SellwildEidUid(id, atype, ext)`; React Native `SellwildEid` and `SellwildEidUid`.

## Location: `setGeo`

Use this if your app already knows where the user is, for example a city or ZIP code they chose. If you don't set `state` or `country`, the SDK may fill them in from the IP address (see [Location](./privacy#location)).

All fields are optional; only the ones you set are sent.

| Field | Type | Example |
|---|---|---|
| `country` | String, ISO 3166-1 **alpha-3** | `"USA"` (not `"US"`) |
| `state` | String | `"NY"` |
| `city` | String | `"New York"` |
| `zip` | String | `"10001"` |
| `metro` | String, DMA code | `"501"` |
| `lat`, `lon` | Number | `40.75`, `-73.99` |
| `type` | Integer: where the location came from. `1` GPS or location services, `2` IP address, `3` entered by the user | `3` |

Known at startup: set it with the `geo` override in `configure`. Known later, or changed: call `setGeo`. Pass `nil` (iOS) or `null` to clear it.

::: code-group

```swift [iOS]
import SellwildSDK

// At startup
let config = await SellwildSDK.configure(
    partnerCode: "YOUR_PARTNER_CODE",
    slug: "YOUR_APP_SLUG"
) {
    $0.geo = SellwildGeo(country: "USA", state: "NY", zip: "10001", type: 3)
}

// Later, when the location changes
SellwildPrebidMobile.setGeo(SellwildGeo(country: "USA", state: "NJ", zip: "07030", type: 3))

// Clear
SellwildPrebidMobile.setGeo(nil)
```

```kotlin [Android]
import com.sellwild.sdk.SellwildGeo
import com.sellwild.sdk.SellwildPrebidMobile
import com.sellwild.sdk.SellwildSDK

// At startup (inside a coroutine)
val config = SellwildSDK.configure(
    partnerCode = "YOUR_PARTNER_CODE",
    slug = "YOUR_APP_SLUG",
) { it.copy(geo = SellwildGeo(country = "USA", state = "NY", zip = "10001", type = 3)) }

// Later, when the location changes
SellwildPrebidMobile.setGeo(SellwildGeo(country = "USA", state = "NJ", zip = "07030", type = 3))

// Clear
SellwildPrebidMobile.setGeo(null)
```

```ts [React Native]
import { configure, setGeo } from '@sellwild/react-native-sdk'

// At startup
const config = await configure('YOUR_PARTNER_CODE', 'YOUR_APP_SLUG', {
  overrides: { geo: { country: 'USA', state: 'NY', zip: '10001', type: 3 } },
})

// Later, when the location changes
setGeo({ country: 'USA', state: 'NJ', zip: '07030', type: 3 })

// Clear
setGeo(null)
```

:::

## Privacy

Both calls add data to ad requests that go to demand partners. See [Privacy and consent](./privacy) for how they change your App Store and Google Play answers.

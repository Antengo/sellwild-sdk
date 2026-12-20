# Add the web widget

The Sellwild web widget puts marketplace listings and ads on your site with one script tag and one or more HTML tags. Sellwild hosts the script and manages its settings, so most changes need no edit to your pages.

## What Sellwild gives you

| Item | What it's for |
|---|---|
| A **code** and a **slug** | They go in the script URL and identify your widget's settings. |
| **ads.txt lines** | The lines to add to your site's ads.txt. See [ads.txt](#ads-txt). |

## 1. Add the script

Put this tag in your page, once, ideally in the `<head>`. Replace `{CODE}` and `{SLUG}` with the values Sellwild gave you.

```html
<script async fetchpriority="high" src="https://widget.sellwild.com/{CODE}/{SLUG}.js"></script>
```

Use the tag exactly as shown:

- `async` lets your page keep building while the script downloads. Without it, nothing below the tag renders until the script arrives.
- `fetchpriority="high"` asks the browser to download it early anyway. With `async` alone, browsers fetch it late, and the widget shows late on slow phones. Browsers that don't know `fetchpriority` ignore it.

## 2. Place the tags

Put a tag where you want the widget or an ad to show. You can use as many as you like, except the sticky banner.

### Marketplace widget

```html
<sellwild-widget></sellwild-widget>
```

A grid of marketplace listings with ads in it. It fills the width of the element you put it in, and picks its number of columns from that width.

### Ad

```html
<sellwild-ad width="300" height="250"></sellwild-ad>
<sellwild-ad width="728" height="90"></sellwild-ad>
```

A single ad of the given size. Use a size you've agreed with Sellwild; 300x250 and 728x90 are the usual ones.

- A 728x90 in a container narrower than 728 px shows a 320x50 instead.
- With no `width` and `height`, the ad takes its size from its container: 728x90 when the container is at least 728 px wide, otherwise 300x250. A 300x250 in a slightly narrower container is scaled down to fit.

### Flip card ad

```html
<sellwild-ad type="flip" width="300" height="250"></sellwild-ad>
```

An ad on one face and a marketplace card on the other. If the container is too narrow for the size you asked for, it shows as a plain ad at the smaller size.

### Sticky bottom banner

```html
<sellwild-ad sticky="bottom"></sellwild-ad>
```

A banner fixed to the bottom of the window. Put the tag anywhere in the page. Only one works per page: a second one is removed.

Add `show-branding="false"` to hide the Sellwild branding on the sticky banner:

```html
<sellwild-ad sticky="bottom" show-branding="false"></sellwild-ad>
```

## Change how the widget looks

You can set these presentation options as attributes on `<sellwild-widget>` (and `flip-card-color` on a flip card `<sellwild-ad>`). Write the name in kebab-case (`font-size`), snake_case (`font_size`) or camelCase (`fontSize`).

```html
<sellwild-widget font-size="16" title-color="#333333" overlay-title="true"></sellwild-widget>
```

| Attribute | Value | What it does |
|---|---|---|
| `overlay-title` | `true` / `false` | Puts each listing's title over its image instead of below it. |
| `title-bottom` | `true` / `false` | Puts the widget's title and link below the grid instead of above it. |
| `search-bottom` | `true` / `false` | Puts the search box below the grid, when search is on. |
| `disable-dark` | `true` / `false` | Turns off the widget's automatic dark-mode styling. Use it when your page handles dark mode itself. |
| `img-bkg` | `true` / `false` | Tints each card with a color taken from its image. |
| `font-size` | number (px) | Base size of card text. |
| `title-size`, `title-size1` to `title-size3` | number (px) | Title size; the numbered ones apply to the 1-, 2- and 3-column layouts. |
| `link-size`, `link-size1` to `link-size3` | number (px) | Link size, the same way. |
| `margin-bottom` | number (px) | Space below each row of cards. |
| `font-color` | color | Default text color. |
| `title-color` | color | Title color. Falls back to `font-color`. |
| `link-color` | color | Link color. Falls back to `font-color`. |
| `price-color` | color | Background of the price badge. |
| `price-font-color` | color | Text color of the price. |
| `flip-card-color` | color | Accent color of flip card ads. |
| `colors` | colors, comma-separated | Palette cycled across the cards. |
| `buy-now-text` | text | Label of the button on each listing. |

A color is a hex value (`#333333`), a color name (`white`), or `rgb()`/`hsl()` with numbers.

Your page's own URL can set the same options as query parameters, for testing: `?font_size=15&title_color=%23333`.

Settings Sellwild saves for your widget are applied after your attributes, so a value Sellwild has saved wins. If an attribute seems to have no effect, ask your Sellwild contact.

Sellwild manages everything else (ads, demand, refresh, listings, layout) for you. Ask your Sellwild contact to change it.

## Single-page apps and infinite scroll

There's no init call. A tag mounts when it's added to the page and cleans up when it's removed, so:

- In a single-page app, render the tags as part of your components. When a route change removes a tag, its ads are removed with it; the new route's tags mount on their own.
- For infinite scroll, add a new `<sellwild-ad>` or `<sellwild-widget>` with each block of content.

Load the script once per page, not once per tag or per route.

## Privacy

- When a reader's browser sends Global Privacy Control, the widget passes the opt-out to demand partners and turns off user ID sharing and syncing for that page.
- If your site runs a TCF or GPP consent tool, tell your Sellwild contact so the widget is set up to use it.

## ads.txt

Sellwild sends you the ads.txt lines; host them in the `ads.txt` file at your domain root (`https://example.com/ads.txt`).

## Go-live checklist

- [ ] The script tag is on every page that shows the widget or ads, with `async` and `fetchpriority="high"`.
- [ ] The tags are where you want them, and there's at most one sticky banner per page.
- [ ] The ads.txt lines are live at your domain root.
- [ ] You've checked the page from a US connection. Sellwild's inventory is US-focused, so a test from outside the US can show no ads.

## Next

- To count views, ad renders and clicks in your own analytics, see [Web ad events](/web/events).
- Questions: [sdk@sellwild.com](mailto:sdk@sellwild.com).

# Add the web widget

The Sellwild web widget puts marketplace listings and ads on your site with one script tag and one or more HTML tags. Sellwild hosts the script and manages its settings, so most changes need no edit to your pages.

## What Sellwild gives you

| Item | What it's for |
|---|---|
| A **code** and a **slug** | They go in the script URL and identify your widget's settings. |
| **ads.txt lines** | The lines to add to your site's ads.txt. See [ads.txt](#ads-txt). |

## 1. Add the script

Put this tag in your page once, ideally in the `<head>`. Replace `{CODE}` and `{SLUG}` with the values Sellwild gave you.

```html
<script async fetchpriority="high" src="https://widget.sellwild.com/{CODE}/{SLUG}.js"></script>
```

Keep both attributes:

- `async` lets the page keep rendering while the script downloads.
- `fetchpriority="high"` makes the browser download it early. With `async` alone it's fetched late, and the widget shows late on slow phones. Browsers that don't support it ignore it.

## 2. Place the tags

Put a tag where you want the widget or an ad to show. You can use as many as you like, except the sticky banner.

### Marketplace widget

```html
<sellwild-widget></sellwild-widget>
```

A grid of marketplace listings with ads in it. It fills the width of its container and picks its number of columns from that width.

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

An ad on one face and a marketplace card on the other. If the container is too narrow for the requested size, it shows as a plain ad at the smaller size.

### Sticky bottom banner

```html
<sellwild-ad sticky="bottom"></sellwild-ad>
```

A banner fixed to the bottom of the window. Put the tag anywhere in the page. Only one works per page: a second one is removed.

## How it looks

Sellwild sets the widget's look (colors, fonts, title and layout) to match your site, and manages ads, demand, refresh and listings for you. Ask your Sellwild contact to change any of it.

## Single-page apps and infinite scroll

There's no init call. A tag mounts when it's added to the page and cleans up when it's removed. Render the tags as part of your components, and add a new tag with each block of infinite-scroll content. Details and a code example: [JavaScript reference](/web/javascript#add-and-remove-tags).

## Privacy

- When a reader's browser sends Global Privacy Control, the widget passes the opt-out to demand partners and stops sharing and syncing user IDs on that page. See [Privacy signals](/web/javascript#privacy-signals).
- If your site runs a TCF or GPP consent tool, tell your Sellwild contact so the widget is set up to read it.

## ads.txt

Sellwild sends you the ads.txt lines. Host them in the `ads.txt` file at your domain root (`https://example.com/ads.txt`). If Sellwild adds a demand partner for your site later, you'll get its line to add too.

## Go-live checklist

- [ ] The script tag is on every page that shows the widget or ads, with `async` and `fetchpriority="high"`.
- [ ] The tags are where you want them, with at most one sticky banner per page.
- [ ] The ads.txt lines are live at your domain root.
- [ ] You've checked the page from a US connection. Sellwild's inventory is US-focused, so a test from outside the US can show no ads.

## Next

- [JavaScript reference](/web/javascript): everything your page's scripts can do with the widget.
- [Web ad events](/web/events): count views, ad renders and clicks in your own analytics.
- [AMP pages](/web/amp) and the [fully managed service](/web/managed-service).
- Questions: [sdk@sellwild.com](mailto:sdk@sellwild.com).

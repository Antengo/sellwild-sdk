# AMP pages

AMP pages can't run the widget script. Instead, Sellwild builds a ready-made AMP page with your marketplace listings and ads, and you embed it with an `amp-iframe`.

## What Sellwild gives you

- A **code** for your AMP embed.
- The **ads.txt lines** for your site, if you don't have them already. See [ads.txt](/web/#ads-txt).

Sellwild builds, hosts and updates the embedded page, its listings and its ads. Its look is set by Sellwild.

## Add the embed

1. Load AMP's `amp-iframe` component in your page's `<head>`, if it isn't there already:

   ```html
   <script async custom-element="amp-iframe"
     src="https://cdn.ampproject.org/v0/amp-iframe-0.1.js"></script>
   ```

2. Put the widget where you want it to show. Replace `{code}` with your code.

   ```html
   <amp-iframe width="300" height="600" layout="responsive"
     sandbox="allow-scripts allow-same-origin allow-popups allow-popups-to-escape-sandbox"
     resizable
     src="https://widget.sellwild.com/amp/{code}.html">
     <div overflow tabindex="0" role="button" aria-label="More">More</div>
     <div placeholder></div>
   </amp-iframe>
   ```

   Keep the `sandbox` values as shown.

## Optional: user sync

Sellwild may also send you a small user-sync frame to add to the page. It helps demand partners recognise returning readers. Add it as sent, once per page.

## Check it

- Open an AMP page with the embed from a US connection. Sellwild's inventory is US-focused, so a test from outside the US can show no ads.
- Confirm the ads.txt lines are live at your domain root.

Questions: [sdk@sellwild.com](mailto:sdk@sellwild.com).

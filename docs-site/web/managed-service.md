# Fully managed service

With Sellwild's fully managed service, Sellwild runs your site's whole ad setup: demand partners, auctions, ad server line items and reporting. You add the widget to your pages and keep your ads.txt current. This page is for web publishers on that service.

## Who does what

| Sellwild | You |
|---|---|
| Sets up and manages your demand partners and their accounts | Add the script and tags to your pages ([Add the web widget](/web/)) |
| Sends you your ads.txt lines, and new ones when a demand partner is added | Host the lines on every domain and subdomain the widget runs on, and keep them current |
| Checks your ads.txt every day and tells you when a line is missing or wrong | Fix the lines Sellwild flags |
| Runs the ad server line items, in Sellwild's ad server or yours | If you keep your own Google Ad Manager, give Sellwild access ([below](#if-you-keep-your-own-google-ad-manager)) |
| Sets up the widget to read your consent tool | Tell Sellwild which consent tool you run, if any |
| Reports your revenue | Send Sellwild your Ad Manager revenue report, if Google revenue books in your network |

## Add the widget

The script and tags are the same as for any web publisher: [Add the web widget](/web/) and the [JavaScript reference](/web/javascript).

## ads.txt

Sellwild sends you a block of lines. Paste it as is; don't retype the IDs. It has this shape:

```text
<managing seller domain>, <your seller ID>, DIRECT
MANAGERDOMAIN=<managing seller domain>
<exchange domain>, <account ID>, DIRECT, <certification ID>
<exchange domain>, <account ID>, RESELLER, <certification ID>
```

| Line | What it tells buyers |
|---|---|
| Managing seller line | Which company sells your inventory, and your seller ID in its sellers.json. It must match that entry exactly. |
| `MANAGERDOMAIN` | That this company manages your ad inventory. |
| Exchange lines | One per demand partner account that sells through Sellwild. Without its line, a buyer drops or never sends bids. |

Host the block in `ads.txt` at the root of **every domain and subdomain the widget runs on** (`https://example.com/ads.txt`, `https://news.example.com/ads.txt`). Keep your other lines next to it.

When Sellwild turns on a new demand partner for your site, you'll get its line. Add it before expecting revenue from that partner.

## If you keep your own Google Ad Manager

Sellwild can run your ads through your own Ad Manager network.

1. **Give Sellwild access.** Sellwild sends you the address of its API user. In Ad Manager, go to **Admin > Access & authorization > Users**, add that address with the role **Administrator**, and check that its status is **Active**. Ad Manager sometimes shows "Error creating user" but creates the user as Inactive; if so, open the user and set it to Active.
2. **Leave the Sellwild ad units and line items to Sellwild.** Sellwild creates them in your network through that user. Don't rename, edit or archive them.
3. **Tell Sellwild before you add competing line items**, such as direct deals or backfill. A fixed-price line item outranks auction bids below its rate, and a backfill that rarely fills leaves slots blank.
4. **Send the revenue report.** Google revenue on your network books in your network, not Sellwild's. Schedule an Ad Manager report to the address Sellwild gives you, so that revenue appears in your Sellwild reports.

## Consent

If your site runs a TCF or GPP consent tool, tell Sellwild which one before go-live, so the widget is set up to read it. Global Privacy Control and the page's own opt-out flag need no setup: see [Privacy signals](/web/javascript#privacy-signals).

## Go-live checklist

- [ ] The script tag and tags are on every page that should show the widget or ads.
- [ ] The full ads.txt block from Sellwild is live on every domain and subdomain the widget runs on.
- [ ] If you keep your own Ad Manager: Sellwild's user is Active with the Administrator role, and the scheduled report is set up.
- [ ] Sellwild knows which consent tool you run, if any.
- [ ] You've checked the page from a US connection. Sellwild's inventory is US-focused, so a test from outside the US can show no ads.

## Contact

Ask your Sellwild contact, or write to [sdk@sellwild.com](mailto:sdk@sellwild.com).

# app-ads.txt

app-ads.txt is a public text file on your website that lists the companies allowed to sell ad space in your app. Demand partners check it before they buy. If Sellwild's lines are missing, many of them won't bid on your app, and you earn less.

## What to do

1. **Get your lines from Sellwild.** Sellwild sends you the exact lines for your app. Use them as sent; don't copy lines from another app or from examples.
2. **Make sure your store listing has a developer website.** Demand partners find your app-ads.txt through the website in your App Store and Google Play listings. Set it in App Store Connect and the Google Play Console if it isn't there.
3. **Host the file at the root of that website,** for example `https://example.com/app-ads.txt`. Not in a subfolder.
4. **Add the lines.** If you already have an app-ads.txt for other ad networks, add Sellwild's lines to it; don't replace the file.
5. **Check it after publishing.** Open `https://<your-website>/app-ads.txt` in a browser. It should load as plain text, without a sign-in page.
6. **Keep it up to date.** When Sellwild sends you changed lines, update the file.

Demand partners re-read the file on their own schedule, so changes can take some time to take effect.

## Line format

Each line names one company, your account with it, and the relationship. The lines Sellwild sends follow this format:

```txt
<ad system domain>, <your account ID>, <DIRECT or RESELLER>, <optional certification ID>
```

For example (placeholder values only):

```txt
example-exchange.com, 12345, DIRECT
```

Lines starting with `#` are comments.

## Help

If you're unsure which website your store listing uses, or you haven't received your lines, email sdk@sellwild.com.

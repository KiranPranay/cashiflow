# Card-network logos

Cards and dues rows show a card's network. A network whose logo file is in
this folder shows that logo on a small white plate, the same as the web app.
A network without a file keeps its text wordmark ("VISA", "AMEX").

| Network          | File             |
|------------------|------------------|
| Visa             | `visa.png`       |
| Mastercard       | `mastercard.png` |
| RuPay            | `rupay.png`      |
| American Express | `amex.png`       |
| Diners Club      | `diners.png`     |

PNG, WebP or JPEG (`visa.webp` works too); Flutter does not draw SVG. Use the
full-colour version made for a white background, and do not stretch or
recolour it. The app reads this folder when it is built, so rebuild after
adding a file.

These are the networks' trademarks, published on their own brand sites under
their own terms (see the web app's `logos/README.md` for the sources). The
files are listed in `.gitignore`, so they are bundled into your own build but
never committed. Visa, Mastercard and RuPay are the web app's own files; Amex
(the 2018 blue-box mark) and Diners Club International are PNG renders of the Wikimedia Commons files
`American_Express_logo_(2018).svg` and `Diners_Club_logo.svg`.

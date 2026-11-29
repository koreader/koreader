# Draft: request to eBooks.com

Shelved: the owner decided to leave eBooks.com out for now and offer free sources only.
Not sent. If that changes, this is for the project owner to edit and send (the only address eBooks.com
publishes is `reading@ebooks.com`; the affiliate sign-up page is
`https://www.ebooks.com/en-us/information/affiliates/`).

Why a request is needed, as verified in November 2026 (see ARCHITECTURE.md):

- Their Terms of Use allow links to the home page only; any other link needs their
  permission, or an affiliate account ("You can link to any page on our website,
  provided you do supply your unique referral code").
- There is no public catalog API. Affiliates are offered an API for a book's cover,
  description and price; its documentation is not public.
- `robots.txt` disallows everything for clients it does not list, so khome must not
  fetch their pages from the device without an agreed channel.

---

**Subject:** Partnership request: a DRM-free eBooks.com storefront on e-ink readers

Hello,

I maintain khome, an open-source reading system for e-ink devices, built on the
KOReader reading engine. I would like its built-in store to send readers to
eBooks.com, and I am writing to ask how to do that with your permission.

What I have in mind:

- The store on the device lists **only DRM-free** EPUB and PDF titles. KOReader cannot
  open Readium LCP or Adobe DRM books, and khome does not, and will not, remove or work
  around copy protection of any kind.
- A reader browses or searches on the device, and buys on their own phone or computer:
  the device shows a QR code that opens the book's page on ebooks.com. khome never
  sees payment details and never automates your checkout.
- After buying, the reader gets the file onto the device over USB or Wi-Fi. If you
  offer partners a way to list a customer's DRM-free purchases and download them, khome
  could offer "My eBooks" as well; if not, that part is simply left out.

What I would need from you:

1. Affiliate membership, and confirmation that deep links to individual book pages
   (for example `aff.asp?AID=<id>&term=<ISBN>`) may be shown as QR codes on the device.
2. Access to whatever catalog interface you offer affiliates or partners (search,
   categories, cover, description, price, formats), and above all a reliable
   **DRM-free flag per format**, so nothing protected is ever listed.
3. The request limits you would like a device-side client to respect, and the
   user-agent you would like it to send.
4. Optionally: an interface for a signed-in customer's DRM-free purchases.

Until I hear from you, khome makes no requests to ebooks.com at all.

Thank you for your time,

[name]
[project URL]

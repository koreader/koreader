--[[--
Curated picks: the books the Store shows until a shop is connected.

This list ships EMPTY. Entries are added by khome maintainers, by hand, one at a time,
and only after checking BOTH of these for the title:

  1. The shop sells it DRM-free (no Readium LCP, no Adobe DRM) in every format listed
     here. If the shop's page doesn't say so plainly, leave the title out.
  2. The shop's terms allow linking to that page this way (many shops only allow it
     through an affiliate programme, or with written permission).

Never copy entries in bulk from a shop's website, and never fill this file with a
program that reads a shop's pages.

Fields of an entry:

    id        unique short name, letters/digits/dashes        (required)
    title     the book's title                                (required)
    author    one name, or `authors = { "A", "B" }`           (required)
    blurb     one or two sentences in our own words           (required)
    formats   { { format = "EPUB", drm = "none" }, … }        (required; drm must be "none")
    buy_url   https link to the book's page at the shop       (required)
    price     { amount = 999, currency = "USD" }              (optional; prices go stale)
    categories, language, publisher, published, isbn, cover   (optional, see khomestore_provider)
    checked   "YYYY-MM-DD": the day the two points above were last checked (required)

The two entries below are examples of the shape only. They are not real products and
their links go nowhere; leave them commented out.
--]]

return {
    -- {
    --     id = "example-one",
    --     title = "An Example Title",
    --     author = "Example Author",
    --     blurb = "One or two plain sentences that say what the book is about.",
    --     formats = { { format = "EPUB", drm = "none" } },
    --     buy_url = "https://shop.example/books/an-example-title",
    --     price = { amount = 999, currency = "USD" },
    --     categories = { "fiction" },
    --     language = "en",
    --     checked = "2026-01-31",
    -- },
    -- {
    --     id = "example-two",
    --     title = "Another Example",
    --     authors = { "First Example", "Second Example" },
    --     blurb = "A second example, this one available in two formats.",
    --     formats = { { format = "EPUB", drm = "none" }, { format = "PDF", drm = "none" } },
    --     buy_url = "https://shop.example/books/another-example",
    --     categories = { "history" },
    --     language = "en",
    --     checked = "2026-01-31",
    -- },
}

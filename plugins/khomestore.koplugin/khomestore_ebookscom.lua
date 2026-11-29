--[[--
eBooks.com: NOT CONNECTED. This file is a placeholder, on purpose.

khome has no agreement with eBooks.com yet, so this provider does nothing: it offers no
features, makes no network request of any kind, and answers every call with "not
connected yet". It must stay that way until eBooks.com has approved a way in.

## Rules for whoever fills this in

- Only through a channel eBooks.com has approved for this use: a partner or affiliate
  API, or a feed they give us. Never by reading their web pages with a program, never
  by automating their site or checkout, never with endpoints found by watching their
  website or apps. Their terms forbid it and so do ours (KHOME_PROMPT.md §3 and §4.3).
- DRM-free titles only. Never add code that removes, bypasses or decrypts copy
  protection, and never plug in a tool that does.
- Never ask for, send or store card details. Buying happens on the reader's phone.
- HTTPS with certificate checks; the session token is kept by `khomestore_secrets`
  (mode 600), the password is never stored, and neither is ever logged.

## What an implementation needs from the approved channel

1. Catalog search and browsing (front-page lists, categories, one book's details),
   with paging.
2. A DRM flag for every format of every title ("none", Readium LCP, Adobe, …), so each
   record can say `drm` truthfully. A title without a clear flag is reported as
   "unknown" and is therefore never shown.
3. An affiliate deep link to the exact book or its checkout page, for
   `purchaseHandoff` (shown as a QR code).
4. The signed-in reader's purchases list, again with a DRM flag per format.
5. A download URL for each DRM-free purchase, with the file's sha256 so the download
   can be verified before it enters the library.

Until then the Store uses the curated picks (`khomestore_curated`) and the free
catalogs (`khomestore_opds`).

Do not add `require` lines for any network module here before that day; a test checks
that this file stays offline.
--]]

local Provider = require("khomestore_provider")
local _ = require("gettext")

local NOT_CONNECTED = _("The eBooks.com store isn't connected yet.")

local EbooksCom = Provider:extend{
    id = "ebookscom",
    name = "eBooks.com",
    --- Always false until an approved channel exists.
    connected = false,
    NOT_CONNECTED = NOT_CONNECTED,
}

function EbooksCom:capabilities()
    return {
        search = false,
        browse = false,
        library = false,
        download = false,
        purchase_handoff = false,
        sign_in = false,
    }
end

function EbooksCom:home(callback)
    callback(nil, NOT_CONNECTED)
end

function EbooksCom:categories(callback)
    callback(nil, NOT_CONNECTED)
end

function EbooksCom:browse(category_id, page, callback)
    callback(nil, NOT_CONNECTED)
end

function EbooksCom:search(query, page, callback)
    callback(nil, NOT_CONNECTED)
end

function EbooksCom:book(id, callback)
    callback(nil, NOT_CONNECTED)
end

function EbooksCom:purchaseHandoff(book, callback)
    callback(nil, NOT_CONNECTED)
end

function EbooksCom:signIn(credentials, callback)
    callback(nil, NOT_CONNECTED)
end

function EbooksCom:restoreSession(session)
    return false
end

function EbooksCom:signOut()
end

function EbooksCom:library(callback)
    callback(nil, NOT_CONNECTED)
end

function EbooksCom:download(item, dest_dir, progress_cb, callback)
    callback(nil, NOT_CONNECTED)
end

return EbooksCom

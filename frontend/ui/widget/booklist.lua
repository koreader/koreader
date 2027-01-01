local DocSettings = require("docsettings")
local IsoLanguage = require("ui/data/isolanguage")
local Menu = require("ui/widget/menu")
local datetime = require("datetime")
local ffiUtil = require("ffi/util")
local sort = require("sort")
local util = require("util")
local _ = require("gettext")
local C_ = _.pgettext
local T = ffiUtil.template

local BookList = Menu:extend{
    covers_fullscreen = true, -- hint for UIManager:_repaint()
    is_borderless = true,
    is_popout = false,
    book_info_cache = {}, -- cache in the base class
}

BookList.strcoll = ffiUtil.strcoll

BookList.leading_articles = {
    af = { "'n", "die" },
    de = { "der", "die", "das", "den", "ein", "eine", "einen", "dem", "des", "einem", "eines" },
    el = { "o", "i", "to", "ta", "tus", "tis", "'enas", "'mia", "'ena", "'enan" },
    en = { "a", "the", "an" },
    eo = { "la", "l'" },
    es = { "el", "la", "lo", "los", "las", "un", "una", "unos", "unas" },
    fr = { "le", "la", "l'", "les", "un", "une", "des", "de la", "de", "d'" },
    hu = { "a", "az", "egy" },
    it = { "lo", "il", "l'", "la", "gli", "i", "le", "uno", "un", "una", "un'",
           "dei", "degli", "delle", "del", "della", "dello", "dell'" },
    nl = { "de", "het", "een", "'n", "'s", "ene", "ener", "enes", "den", "der", "des", "'t" },
    pl = {},
    pt = { "a", "o", "os", "as", "um", "uns", "uma", "umas" },
    ro = { "un", "o", "nişte" },
    sv = { "en", "ett", "det", "den", "de" },
    tr = { "bir" },
}

local leading_article_langs = {}
local leading_article_prefixes = {}

local function getLeadingArticlePrefixes(lang)
    local lang_id = lang or false
    lang = leading_article_langs[lang_id]
    if not lang then
        lang = lang_id or G_reader_settings:readSetting("language", "en")
        lang = lang:lower():match("^%a+")
        lang = lang and IsoLanguage:getBCPLanguageTag(lang)
        if not BookList.leading_articles[lang] then
            lang = "en"
        end
        leading_article_langs[lang_id] = lang
    end
    local prefixes = leading_article_prefixes[lang]
    if not prefixes then
        prefixes = {}
        for _, article in ipairs(BookList.leading_articles[lang]) do
            if article:sub(-1) == "'" then
                local stem = article:sub(1, -2)
                table.insert(prefixes, article)
                table.insert(prefixes, stem .. "\u{2019}") -- right single quotation mark
                table.insert(prefixes, stem .. "\u{00B4}") -- acute accent
            else
                table.insert(prefixes, article .. " ")
            end
        end
        leading_article_prefixes[lang] = prefixes
    end
    return prefixes
end

function BookList.removeLeadingArticle(str, lang)
    local start = str:match("^%s*()")
    local lower_str = str:lower()
    for _, prefix in ipairs(getLeadingArticlePrefixes(lang)) do
        if lower_str:sub(start, start + #prefix - 1) == prefix then
            local rest = str:sub(start + #prefix):match("^%s*(.-)$")
            if rest ~= "" then
                return rest
            end
        end
    end
    return str
end

function BookList.updateSortTextFunc()
    BookList.getSortText = G_reader_settings:isTrue("sort_ignore_articles") and BookList.removeLeadingArticle
        or function() end
end
BookList.updateSortTextFunc()

function BookList.compareSortTitles(a_sort, b_sort, a_str, b_str, compare_func)
    compare_func = compare_func or BookList.strcoll
    if not (a_sort or b_sort) then
        return compare_func(a_str, b_str)
    end
    a_sort, b_sort = a_sort or a_str, b_sort or b_str
    if compare_func(a_sort, b_sort) then
        return true
    elseif compare_func(b_sort, a_sort) then
        return false
    end
    return compare_func(a_str, b_str)
end

-- text is the menu choice. selected_text follows "Sort by" in the parent menu.
BookList.collates = {
    strcoll = {
        text = C_("File sorting", "Name"),
        selected_text = _("name"),
        menu_order = 10,
        can_collate_mixed = true,
        init_sort_func = function()
            return function(a, b)
                return BookList.compareSortTitles(a.sort_text, b.sort_text, a.text, b.text)
            end
        end,
        item_func = function(item)
            item.sort_text = BookList.getSortText(item.text)
        end,
    },
    natural = {
        text = _("Name (natural sorting)"),
        selected_text = _("name (natural sorting)"),
        menu_order = 20,
        can_collate_mixed = true,
        init_sort_func = function(cache)
            local natsort
            natsort, cache = sort.natsort_cmp(cache)
            return function(a, b)
                return BookList.compareSortTitles(a.sort_text, b.sort_text, a.text, b.text, natsort)
            end, cache
        end,
        item_func = function(item)
            item.sort_text = BookList.getSortText(item.text)
        end,
    },
    access = {
        text = _("Last read date"),
        selected_text = _("last read date"),
        menu_order = 30,
        compares_names = false,
        can_collate_mixed = true,
        init_sort_func = function()
            return function(a, b)
                return a.attr.access > b.attr.access
            end
        end,
        mandatory_func = function(item)
            return datetime.secondsToDateTime(item.attr.access, nil, true)
        end,
    },
    date = {
        text = _("Date modified"),
        selected_text = _("date modified"),
        menu_order = 40,
        compares_names = false,
        can_collate_mixed = true,
        init_sort_func = function()
            return function(a, b)
                return a.attr.modification > b.attr.modification
            end
        end,
        mandatory_func = function(item)
            return datetime.secondsToDateTime(item.attr.modification, nil, true)
        end,
    },
    size = {
        text = _("Size"),
        selected_text = _("size"),
        menu_order = 50,
        compares_names = false,
        init_sort_func = function()
            return function(a, b)
                return a.attr.size < b.attr.size
            end
        end,
    },
    type = {
        text = _("Type"),
        selected_text = _("type"),
        menu_order = 60,
        init_sort_func = function()
            return function(a, b)
                if (a.suffix or b.suffix) and a.suffix ~= b.suffix then
                    return BookList.strcoll(a.suffix, b.suffix)
                end
                return BookList.compareSortTitles(a.sort_text, b.sort_text, a.text, b.text)
            end
        end,
        item_func = function(item)
            item.suffix = util.getFileNameSuffix(item.text)
            item.sort_text = BookList.getSortText(item.text)
        end,
    },
    percent_unopened_first = {
        text = _("Percent - unopened first"),
        selected_text = _("percent - unopened first"),
        menu_order = 70,
        init_sort_func = function()
            return function(a, b)
                if a.opened == b.opened then
                    if a.opened then
                        return a.percent_finished < b.percent_finished
                    end
                    return BookList.compareSortTitles(a.sort_text, b.sort_text, a.text, b.text)
                end
                return b.opened
            end
        end,
        item_func = function(item)
            local book_info = BookList.getBookInfo(item.path)
            item.opened = book_info.been_opened
            -- smooth 2 decimal points (0.00) instead of 16 decimal points
            item.percent_finished = util.round_decimal(book_info.percent_finished or 0, 2)
            item.sort_text = BookList.getSortText(item.text)
        end,
        mandatory_func = function(item)
            return item.opened and string.format("%d\u{202F}%%", 100 * item.percent_finished) or "–"
        end,
    },
    percent_unopened_last = {
        text = _("Percent - unopened last"),
        selected_text = _("percent - unopened last"),
        menu_order = 80,
        init_sort_func = function()
            return function(a, b)
                if a.opened == b.opened then
                    if a.opened then
                        return a.percent_finished < b.percent_finished
                    end
                    return BookList.compareSortTitles(a.sort_text, b.sort_text, a.text, b.text)
                end
                return a.opened
            end
        end,
        item_func = function(item)
            local book_info = BookList.getBookInfo(item.path)
            item.opened = book_info.been_opened
            -- smooth 2 decimal points (0.00) instead of 16 decimal points
            item.percent_finished = util.round_decimal(book_info.percent_finished or 0, 2)
            item.sort_text = BookList.getSortText(item.text)
        end,
        mandatory_func = function(item)
            return item.opened and string.format("%d\u{202F}%%", 100 * item.percent_finished) or "–"
        end,
    },
    percent_natural = {
        -- sort 90% > 50% > 0% > on hold > unopened > 100%, finished or abandoned
        text = _("Percent – unopened – finished or abandoned last"),
        selected_text = _("percent – unopened – finished or abandoned last"),
        menu_order = 90,
        init_sort_func = function(cache)
            local natsort
            natsort, cache = sort.natsort_cmp(cache)
            local sortfunc =  function(a, b)
                if a.sort_percent == b.sort_percent then
                    return BookList.compareSortTitles(a.sort_text, b.sort_text, a.text, b.text, natsort)
                elseif a.sort_percent == 1 then
                    return false
                elseif b.sort_percent == 1 then
                    return true
                else
                    return a.sort_percent > b.sort_percent
                end
            end
            return sortfunc, cache
        end,
        item_func = function(item)
            local book_info = BookList.getBookInfo(item.path)
            item.opened = book_info.been_opened
            local percent_finished = book_info.percent_finished
            local sort_percent
            if item.opened then
                -- Use the status for sorting without changing the displayed progress.
                if BookList.isFinishedOrAbandoned(book_info.status) then
                    sort_percent = 1.0
                elseif book_info.status == "abandoned" then
                    sort_percent = -0.01
                end
            end
            -- smooth 2 decimal points (0.00) instead of 16 decimal points
            item.sort_percent = sort_percent or util.round_decimal(percent_finished or -1, 2)
            item.percent_finished = percent_finished or 0
            item.sort_text = BookList.getSortText(item.text)
        end,
        mandatory_func = function(item)
            return item.opened and string.format("%d\u{202F}%%", 100 * item.percent_finished) or "–"
        end,
    },
    title = {
        text = _("Title"),
        selected_text = _("title"),
        menu_order = 100,
        item_func = function(item, ui)
            local doc_props = ui.bookinfo:getDocProps(item.path or item.file)
            item.sort_text = BookList.getSortText(doc_props.display_title, doc_props.language)
            item.doc_props = doc_props
        end,
        init_sort_func = function()
            return function(a, b)
                return BookList.compareSortTitles(a.sort_text, b.sort_text,
                    a.doc_props.display_title, b.doc_props.display_title)
            end
        end,
    },
    authors = {
        text = _("Authors"),
        selected_text = _("authors"),
        menu_order = 110,
        item_func = function(item, ui)
            local doc_props = ui.bookinfo:getDocProps(item.path or item.file)
            doc_props.authors = doc_props.authors or "\u{FFFF}" -- sorted last
            item.sort_text = BookList.getSortText(doc_props.display_title, doc_props.language)
            item.doc_props = doc_props
        end,
        init_sort_func = function()
            return function(a, b)
                if a.doc_props.authors ~= b.doc_props.authors then
                    return BookList.strcoll(a.doc_props.authors, b.doc_props.authors)
                end
                return BookList.compareSortTitles(a.sort_text, b.sort_text,
                    a.doc_props.display_title, b.doc_props.display_title)
            end
        end,
    },
    series = {
        text = _("Series"),
        selected_text = _("series"),
        menu_order = 120,
        item_func = function(item, ui)
            local doc_props = ui.bookinfo:getDocProps(item.path or item.file)
            doc_props.series = doc_props.series or "\u{FFFF}"
            doc_props.series_index = tonumber(doc_props.series_index)
            item.sort_text = BookList.getSortText(doc_props.display_title, doc_props.language)
            item.doc_props = doc_props
        end,
        init_sort_func = function()
            return function(a, b)
                if a.doc_props.series ~= b.doc_props.series then
                    return BookList.strcoll(a.doc_props.series, b.doc_props.series)
                end
                if a.doc_props.series_index and b.doc_props.series_index then
                    return a.doc_props.series_index < b.doc_props.series_index
                end
                return BookList.compareSortTitles(a.sort_text, b.sort_text,
                    a.doc_props.display_title, b.doc_props.display_title)
            end
        end,
    },
    keywords = {
        text = _("Keywords"),
        selected_text = _("keywords"),
        menu_order = 130,
        item_func = function(item, ui)
            local doc_props = ui.bookinfo:getDocProps(item.path or item.file)
            doc_props.keywords = doc_props.keywords or "\u{FFFF}"
            item.sort_text = BookList.getSortText(doc_props.display_title, doc_props.language)
            item.doc_props = doc_props
        end,
        init_sort_func = function()
            return function(a, b)
                if a.doc_props.keywords ~= b.doc_props.keywords then
                    return BookList.strcoll(a.doc_props.keywords, b.doc_props.keywords)
                end
                return BookList.compareSortTitles(a.sort_text, b.sort_text,
                    a.doc_props.display_title, b.doc_props.display_title)
            end
        end,
    },
    rating = {
        text = _("Rating"),
        selected_text = _("rating"),
        menu_order = 140,
        item_func = function(item, ui)
            local file = item.path or item.file
            item.doc_props = ui.bookinfo:getDocProps(file)
            item.rating = BookList.getBookInfo(file).rating or 0
            item.sort_text = BookList.getSortText(item.doc_props.display_title, item.doc_props.language)
        end,
        init_sort_func = function()
            return function(a, b)
                if a.rating ~= b.rating then
                    return a.rating > b.rating
                end
                return BookList.compareSortTitles(a.sort_text, b.sort_text,
                    a.doc_props.display_title, b.doc_props.display_title)
            end
        end,
        mandatory_func = function(item)
            return BookList.getBookRatingString(item.rating)
        end,
    },
}

function BookList.getCollateSortFunc(collate)
    return BookList.collates[collate or "strcoll"].init_sort_func()
end

function BookList:init()
    self.title_bar_fm_style = not self.custom_title_bar
    Menu.init(self)
end

-- BookInfo

function BookList.setBookInfoCache(file, doc_settings)
    local book_info = {
        been_opened      = true,
        status           = nil,
        rating           = nil,
        pages            = BookList.getBookPages(doc_settings),
        has_annotations  = nil,
        percent_finished = doc_settings:readSetting("percent_finished"),
    }
    local summary = doc_settings:readSetting("summary")
    book_info.status = BookList.normalizeReadingStatus(summary and summary.status)
    book_info.rating = summary and summary.rating or 0
    local annotations = doc_settings:readSetting("annotations")
    if annotations then
        book_info.has_annotations = #annotations > 0
    else
        local highlight = doc_settings:readSetting("highlight")
        book_info.has_annotations = highlight and next(highlight) and true
    end
    BookList.book_info_cache[file] = book_info
end

function BookList.setBookInfoCacheProperty(file, prop_name, prop_value)
    if prop_name == "been_opened" and prop_value == false then
        BookList.book_info_cache[file] = { been_opened = false }
    else
        BookList.book_info_cache[file] = BookList.book_info_cache[file] or {}
        BookList.book_info_cache[file][prop_name] = prop_value
        BookList.book_info_cache[file].been_opened = true
    end
end

function BookList.resetBookInfoCache(file)
    BookList.book_info_cache[file] = nil
end

function BookList.hasBookInfoCache(file)
    local book_info = BookList.book_info_cache[file]
    return book_info ~= nil and (book_info.been_opened == false or book_info.status ~= nil)
end

function BookList.getBookPages(doc_settings)
    local pages = doc_settings:isTrue("pagemap_use_page_labels")
        and doc_settings:readSetting("pagemap_doc_pages")
         or doc_settings:readSetting("doc_pages")
    if pages then
        return pages
    end
    local stats = doc_settings:readSetting("stats")
    if stats and stats.pages and stats.pages ~= 0 then -- crengine with statistics disabled stores 0
        return stats.pages
    end
end

function BookList.getBookInfo(file)
    if not BookList.hasBookInfoCache(file) then
        if DocSettings:hasSidecarFile(file) then
            BookList.setBookInfoCache(file, DocSettings:open(file))
        else
            BookList.book_info_cache[file] = { been_opened = false }
        end
    end
    return BookList.book_info_cache[file]
end

function BookList.hasBookBeenOpened(file)
    local book_info = BookList.book_info_cache[file]
    local been_opened = book_info and book_info.been_opened
    if been_opened == nil then -- not cached yet
        been_opened = DocSettings:hasSidecarFile(file)
        BookList.book_info_cache[file] = { been_opened = been_opened }
    end
    return been_opened
end

function BookList.getDocSettings(file)
    local doc_settings = DocSettings:open(file)
    if not BookList.hasBookInfoCache(file) then
        BookList.setBookInfoCache(file, doc_settings)
    end
    return doc_settings
end

function BookList.getBookStatus(file)
    local book_info = BookList.getBookInfo(file)
    return book_info.been_opened and book_info.status or "new"
end

-- Existing sidecars use "abandoned" for "On hold". Keep it for compatibility.
-- "dnf" (did not finish) is the distinct, user-visible "Abandoned" status.
function BookList.getBookStatuses(include_new)
    local statuses = { "reading", "abandoned", "complete", "dnf" }
    if include_new then
        table.insert(statuses, 1, "new")
    end
    return statuses
end

function BookList.isFinishedOrAbandoned(status)
    return status == "complete" or status == "dnf"
end

local status_strings = {
    all       = C_("Status of group of books", "All"),
    deleted   = C_("Status of group of books", "Deleted"),
    new       = C_("Status of group of books", "New"),      -- no sidecar file
    reading   = C_("Status of group of books", "Reading"),  -- doc_settings.summary.status
    abandoned = C_("Status of group of books", "On hold"),  -- doc_settings.summary.status
    complete  = C_("Status of group of books", "Finished"), -- doc_settings.summary.status
    dnf       = C_("Status of group of books", "Abandoned"),
}

local status_strings_singular = {
    reading   = C_("Status of single book", "Reading"),
    abandoned = C_("Status of single book", "On hold"),
    complete  = C_("Status of single book", "Finished"),
    dnf       = C_("Status of single book", "Abandoned"),
}

-- Status values after a label can differ from the standalone choices above.
local status_values = {
    all       = C_("Status of group of books", "all"),
    deleted   = C_("Status of group of books", "deleted"),
    new       = C_("Status of group of books", "new"),
    reading   = C_("Status of group of books", "reading"),
    abandoned = C_("Status of group of books", "on hold"),
    complete  = C_("Status of group of books", "finished"),
    dnf       = C_("Status of group of books", "abandoned"),
}

local status_values_singular = {
    new       = C_("Status of single book", "new"),
    reading   = C_("Status of single book", "reading"),
    abandoned = C_("Status of single book", "on hold"),
    complete  = C_("Status of single book", "finished"),
    dnf       = C_("Status of single book", "abandoned"),
}

function BookList.getBookStatusValue(status, singular)
    return singular and status_values_singular[status] or status_values[status]
end

-- Only assignable statuses belong in a book's summary.
function BookList.normalizeReadingStatus(status)
    return status_strings_singular[status] and status or "reading"
end

function BookList.getBookStatusString(status, with_prefix, singular)
    if with_prefix then
        local value = BookList.getBookStatusValue(status, singular)
        return value and T(_("Status: %1"), value)
    end
    return singular and status_strings_singular[status] or status_strings[status]
end

-- Filters include unopened books. Only the reading statuses can be assigned.
function BookList.getStatusSelectorValues(for_filter)
    local values = {}
    for _, status in ipairs(BookList.getBookStatuses(for_filter)) do
        table.insert(values, { BookList.getBookStatusString(status, false, not for_filter), status })
    end
    return values
end

function BookList.getBookRatingString(rating)
    return ({ "☆☆☆☆☆", "★☆☆☆☆", "★★☆☆☆", "★★★☆☆", "★★★★☆", "★★★★★" })[rating + 1]
end

return BookList

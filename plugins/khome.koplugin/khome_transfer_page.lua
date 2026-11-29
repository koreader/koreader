--[[
The web page behind "Send books over Wi-Fi": one self-contained HTML document
(no external fonts, scripts or images) served by khome_transfer.lua.

    local Page = require("khome_transfer_page")
    local html = Page.render{ nonce = "…", ext = { "epub", "pdf" } }
    local csp  = Page.csp("…")

Every user-visible string is a `_()` string defined here, HTML-escaped into the
markup or handed to the script as JSON, so nothing is ever built with innerHTML.
The script and the style sheet carry a per-session nonce; the Content-Security-Policy
allows nothing else.
--]]

local _ = require("gettext")

local Page = {}

-- Strings used by the markup ({{key}} in the template).
function Page.htmlStrings()
    return {
        title = _("Send books to this Kindle"),
        code_intro = _("Type the code shown on the Kindle screen."),
        code_label = _("Code"),
        code_button = _("Continue"),
        hint = _("Choose the books you want to send. Keep the Kindle on its Wi-Fi screen until they have all arrived."),
        choose = _("Choose books"),
        drop = _("On a computer you can also drag books onto this page."),
        noscript = _("This page needs JavaScript. Turn it on in your browser, then reload the page."),
    }
end

-- Strings used by the script (the S object).
function Page.scriptStrings()
    return {
        code_wrong = _("That code doesn't match. Check the Kindle screen and try again."),
        stale = _("This page is out of date. Scan the code on the Kindle screen again, or type the code it shows now."),
        offline = _("Couldn't reach the Kindle. Check that its Wi-Fi screen is still open and that you are on the same Wi-Fi."),
        waiting = _("Waiting"),
        sending = _("Sending…"),
        sent = _("Sent"),
        sent_as = _("Sent as %1"),
        not_book = _("This isn't a book file the Kindle can open."),
        empty = _("This file is empty."),
        too_big = _("This book is too big to send over Wi-Fi."),
        failed = _("This book couldn't be sent. Try again."),
    }
end

local HTML_ESCAPES = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;", ["'"] = "&#39;" }

function Page.escape(text)
    return (tostring(text):gsub("[&<>\"']", HTML_ESCAPES))
end

--[[
A tiny JSON encoder: strings, numbers, booleans, arrays and string-keyed objects.
It also escapes <, >, & and the two Unicode line separators, so the result is safe
to drop inside a <script> element as well as to send as a response body.
--]]
local function jsonString(s)
    s = s:gsub('[%z\1-\31\\"<>&\127]', function(c)
        if c == "\\" then return "\\\\" end
        if c == '"' then return '\\"' end
        if c == "\n" then return "\\n" end
        return string.format("\\u%04x", c:byte())
    end)
    s = s:gsub("\226\128\168", "\\u2028"):gsub("\226\128\169", "\\u2029")
    return '"' .. s .. '"'
end

function Page.json(value)
    local kind = type(value)
    if kind == "string" then
        return jsonString(value)
    elseif kind == "number" then
        if value ~= value or value == math.huge or value == -math.huge then return "null" end
        if value == math.floor(value) then return string.format("%.0f", value) end
        return tostring(value)
    elseif kind == "boolean" then
        return value and "true" or "false"
    elseif kind == "table" then
        local parts = {}
        if #value > 0 or next(value) == nil then
            for i, item in ipairs(value) do parts[i] = Page.json(item) end
            return "[" .. table.concat(parts, ",") .. "]"
        end
        local keys = {}
        for key in pairs(value) do keys[#keys + 1] = tostring(key) end
        table.sort(keys)
        for i, key in ipairs(keys) do
            parts[i] = jsonString(key) .. ":" .. Page.json(value[key])
        end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    return "null"
end

-- The policy sent with the page: only our own nonce'd script and style, requests to
-- ourselves only, no framing, no forms, no plugins.
function Page.csp(nonce)
    return table.concat({
        "default-src 'none'",
        "script-src 'nonce-" .. nonce .. "'",
        "style-src 'nonce-" .. nonce .. "'",
        "connect-src 'self'",
        "img-src data:",
        "base-uri 'none'",
        "form-action 'none'",
        "frame-ancestors 'none'",
    }, "; ")
end

local TEMPLATE = [==[<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<meta name="robots" content="noindex">
<title>{{title}}</title>
<link rel="icon" href="data:,">
<style nonce="{{!nonce}}">
* { box-sizing: border-box; }
html { -webkit-text-size-adjust: 100%; }
body {
  margin: 0; padding: 1.25rem 1rem 3rem;
  font: 1.2rem/1.45 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
  color: #111; background: #fff;
}
main { max-width: 34rem; margin: 0 auto; }
h1 { font-size: 1.7rem; line-height: 1.2; margin: 0.5rem 0 1rem; }
p { margin: 0 0 1rem; }
[hidden] { display: none !important; }
.btn {
  display: block; width: 100%; min-height: 3.6rem; padding: 1rem;
  font: inherit; font-weight: 700; font-size: 1.3rem; text-align: center;
  color: #fff; background: #111; border: 2px solid #111; border-radius: 0.6rem;
  cursor: pointer; -webkit-appearance: none; appearance: none;
}
.btn:focus-visible, input:focus-visible + .btn { outline: 4px solid #1a73e8; outline-offset: 3px; }
.btn:active { background: #444; }
.vh { position: absolute; width: 1px; height: 1px; overflow: hidden; opacity: 0; }
#code {
  display: block; width: 100%; min-height: 3.6rem; margin: 0 0 1rem; padding: 0.6rem 0.8rem;
  font: 1.4rem/1.2 ui-monospace, Menlo, Consolas, monospace; letter-spacing: 0.06em; text-transform: uppercase;
  color: #111; background: #fff; border: 2px solid #111; border-radius: 0.6rem;
}
label.text { display: block; font-weight: 700; margin: 0 0 0.3rem; }
.msg { color: #a40000; font-weight: 700; min-height: 1.5em; margin-top: 1rem; }
.small { color: #444; font-size: 1rem; margin-top: 1rem; }
ul { list-style: none; margin: 1.5rem 0 0; padding: 0; }
li { padding: 0.9rem 0; border-top: 1px solid #bbb; }
.name { font-weight: 700; overflow-wrap: anywhere; }
.bar { height: 0.8rem; margin: 0.5rem 0; background: #e4e4e4; border: 1px solid #777; border-radius: 0.4rem; overflow: hidden; }
.fill { width: 0; height: 100%; background: #111; }
.state { font-size: 1.05rem; }
li.ok .state { color: #0a5c0a; font-weight: 700; }
li.ok .state::before { content: "\2713\00a0"; }
li.bad .state { color: #a40000; font-weight: 700; }
li.bad .bar, li.ok .bar { display: none; }
body.drag { outline: 6px dashed #111; outline-offset: -10px; }
</style>
</head>
<body>
<main>
<h1>{{title}}</h1>

<section id="code-box" hidden>
<p>{{code_intro}}</p>
<label class="text" for="code">{{code_label}}</label>
<input id="code" type="text" autocomplete="off" autocapitalize="characters" autocorrect="off" spellcheck="false" maxlength="40" placeholder="XXXX-XXXX-XXXX-XXXX">
<button class="btn" id="code-ok" type="button">{{code_button}}</button>
<p class="msg" id="code-msg" role="alert"></p>
</section>

<section id="send-box" hidden>
<p>{{hint}}</p>
<input class="vh" id="files" type="file" multiple accept="{{!accept}}">
<label class="btn" for="files" id="choose">{{choose}}</label>
<p class="small" id="drop-hint" hidden>{{drop}}</p>
<ul id="list" aria-live="polite"></ul>
</section>

<noscript><p class="msg">{{noscript}}</p></noscript>
</main>
<script nonce="{{!nonce}}">
(function () {
"use strict";
var S = {{!strings}};
var EXT = {{!ext}};
var token = "", maxSize = 0, queue = [], busy = false;

function $(id) { return document.getElementById(id); }
function show(id, on) { $(id).hidden = !on; }
function clean(s) { return String(s || "").toUpperCase().replace(/[^0-9A-Z]/g, ""); }

function hello(t, cb) {
  var x = new XMLHttpRequest();
  x.open("GET", "/api/hello");
  x.setRequestHeader("X-Khome-Token", t);
  x.timeout = 10000;
  x.onload = function () {
    var d = null;
    if (x.status === 200) { try { d = JSON.parse(x.responseText); } catch (e) { d = null; } }
    if (d && d.ok) { cb("ok", d); } else if (x.status === 403) { cb("denied"); } else { cb("error"); }
  };
  x.onerror = x.ontimeout = function () { cb("error"); };
  x.send();
}

function askCode(msg) {
  token = "";
  show("send-box", false);
  show("code-box", true);
  $("code-msg").textContent = msg || "";
}

function enter(t, fromLink) {
  t = clean(t);
  if (!t) { askCode(""); return; }
  hello(t, function (result, d) {
    if (result === "ok") {
      token = t;
      maxSize = d.max || 0;
      if (d.ext && d.ext.length) { EXT = d.ext; }
      show("code-box", false);
      show("send-box", true);
    } else if (result === "denied") {
      askCode(fromLink ? S.stale : S.code_wrong);
    } else {
      askCode(S.offline);
    }
  });
}

function isBook(name) {
  var n = name.toLowerCase();
  for (var i = 0; i < EXT.length; i++) {
    var e = "." + EXT[i];
    if (n.length > e.length && n.slice(-e.length) === e) { return true; }
  }
  return false;
}

function makeRow(name) {
  var li = document.createElement("li");
  var title = document.createElement("div");
  var bar = document.createElement("div");
  var fill = document.createElement("div");
  var state = document.createElement("div");
  title.className = "name"; bar.className = "bar"; fill.className = "fill"; state.className = "state";
  title.textContent = name;
  state.textContent = S.waiting;
  bar.appendChild(fill);
  li.appendChild(title); li.appendChild(bar); li.appendChild(state);
  $("list").appendChild(li);
  return { li: li, fill: fill, state: state };
}
function progress(row, part) {
  row.fill.style.width = Math.max(0, Math.min(100, Math.round(part * 100))) + "%";
}
function finish(row, good, text) {
  row.li.className = good ? "ok" : "bad";
  row.state.textContent = text;
}

function send(job, done) {
  var x = new XMLHttpRequest();
  x.open("PUT", "/upload?name=" + encodeURIComponent(job.file.name));
  x.setRequestHeader("X-Khome-Token", token);
  x.setRequestHeader("Content-Type", "application/octet-stream");
  job.row.state.textContent = S.sending;
  x.upload.onprogress = function (e) {
    if (e.lengthComputable && e.total > 0) { progress(job.row, e.loaded / e.total); }
  };
  x.onload = function () {
    var d = null;
    try { d = JSON.parse(x.responseText); } catch (e) { d = null; }
    if (x.status === 201 && d && d.ok) {
      progress(job.row, 1);
      finish(job.row, true, d.name === job.file.name ? S.sent : S.sent_as.replace("%1", d.name));
    } else if (x.status === 403) {
      finish(job.row, false, S.stale);
      while (queue.length) { finish(queue.shift().row, false, S.stale); }
      askCode(S.stale);
    } else {
      finish(job.row, false, (d && d.message) || S.failed);
    }
    done();
  };
  x.onerror = x.onabort = function () { finish(job.row, false, S.offline); done(); };
  x.send(job.file);
}

function next() {
  if (busy) { return; }
  var job = queue.shift();
  if (!job) { return; }
  busy = true;
  send(job, function () { busy = false; next(); });
}

function addFiles(files) {
  if (!token || !files) { return; }
  for (var i = 0; i < files.length; i++) {
    var f = files[i], row = makeRow(f.name);
    if (!isBook(f.name)) { finish(row, false, S.not_book); }
    else if (f.size === 0) { finish(row, false, S.empty); }
    else if (maxSize && f.size > maxSize) { finish(row, false, S.too_big); }
    else { queue.push({ file: f, row: row }); }
  }
  next();
}

var input = $("files");
var touch = /Android|iPhone|iPad|iPod/.test(navigator.userAgent) ||
  (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
if (touch) {
  // Phone file pickers grey out book types they don't know; the Kindle checks anyway.
  input.removeAttribute("accept");
} else {
  show("drop-hint", true);
}
input.addEventListener("change", function () {
  addFiles(input.files);
  input.value = "";
});
$("code-ok").addEventListener("click", function () { enter($("code").value, false); });
$("code").addEventListener("keydown", function (e) {
  if (e.key === "Enter" || e.keyCode === 13) { enter($("code").value, false); }
});
document.addEventListener("dragover", function (e) {
  if (token) { e.preventDefault(); document.body.className = "drag"; }
});
document.addEventListener("dragleave", function () { document.body.className = ""; });
document.addEventListener("drop", function (e) {
  e.preventDefault();
  document.body.className = "";
  if (e.dataTransfer) { addFiles(e.dataTransfer.files); }
});
window.addEventListener("beforeunload", function (e) {
  if (busy) { e.preventDefault(); e.returnValue = ""; }
});
window.addEventListener("hashchange", function () { enter(location.hash.slice(1), true); });

enter(location.hash.slice(1), true);
})();
</script>
</body>
</html>
]==]

--[[
Build the page.
  opts.nonce  the per-session nonce (letters and digits only)
  opts.ext    list of accepted file endings without the dot, e.g. { "epub", "fb2.zip" }
--]]
function Page.render(opts)
    local nonce = tostring(opts.nonce or "")
    assert(nonce ~= "" and not nonce:find("[^%w]"), "bad nonce")
    local ext = {}
    local accept = {}
    for _i, e in ipairs(opts.ext or {}) do
        if not e:find("[^%w%.]") then
            ext[#ext + 1] = e
            accept[#accept + 1] = "." .. e
        end
    end
    local raw = {
        nonce = nonce,
        accept = table.concat(accept, ","),
        strings = Page.json(Page.scriptStrings()),
        ext = Page.json(ext),
    }
    local strings = Page.htmlStrings()
    local html = TEMPLATE:gsub("{{(!?)([%w_]+)}}", function(is_raw, key)
        if is_raw == "!" then
            return raw[key] or ""
        end
        return Page.escape(strings[key] or "")
    end)
    return html
end

return Page

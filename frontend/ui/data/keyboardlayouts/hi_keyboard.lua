-- Hindi / Marathi (Devanagari) keyboard, based on InScript, the standard Indian layout:
-- vowels are on the left, consonants on the right, and Shift gives the aspirated
-- consonant or the independent vowel.
-- Differences from InScript:
--   1. The digit keys have Devanagari digits on Shift.
--   2. Letters that Hindi and Marathi don't use are replaced with visarga (ः), candra e (ॅ),
--      vocalic r (ृ ऋ), danda (। ॥) and "?".
-- Swiping up gives the key's other-layer character. Nukta letters (क़ ज़ ड़...) are on swipe
-- right, and common conjuncts (क्ष त्र ज्ञ श्र) on swipe left.

local en_popup = dofile("frontend/ui/data/keyboardlayouts/keypopup/en_popup.lua")
local hi_keyboard = dofile("frontend/ui/data/keyboardlayouts/en_keyboard.lua") -- fresh copy, en is untouched
local en_keys = hi_keyboard.keys

-- Copy of a popup with overrides.
local function derive(base, overrides)
    local t = {}
    for k, v in pairs(base or {}) do t[k] = v end
    for k, v in pairs(overrides) do t[k] = v end
    return t
end

local zwnj = { label = "ZWNJ", key = "\u{200C}" }
local zwj = { label = "ZWJ", key = "\u{200D}" }

-- Popup for "char", with "other" (the character on the other layer) on swipe up.
local function popup(char, other, extras)
    return derive(extras, { char, north = other, alt_label = other })
end

-- Key with its 4 layers: Shift, normal, Sym+Shift, Sym.
-- The Sym layers are taken from "sym", a key of the English layout, or given as a list.
local function key(normal, shifted, sym, normal_extras, shifted_extras)
    return {
        popup(shifted, normal, shifted_extras),
        popup(normal, shifted, normal_extras),
        sym[3] or sym[1],
        sym[4] or sym[2],
    }
end

local digits = { "१", "२", "३", "४", "५", "६", "७", "८", "९", "०" }
local row1 = {}
for i, digit in ipairs(digits) do
    local en_key = en_keys[1][i]
    local latin = en_key[2]
    row1[i] = {
        { digit, north = latin[1], alt_label = latin[1] },
        derive(latin, { north = digit, alt_label = digit }),
        en_key[3],
        en_key[4],
    }
end

local en2, en3, en4 = en_keys[2], en_keys[3], en_keys[4]

local row2 = { width = 0.833,
    key("ौ", "औ", en2[1]),
    key("ै", "ऐ", en2[2]),
    key("ा", "आ", en2[3]),
    key("ी", "ई", en2[4]),
    key("ू", "ऊ", en2[5]),
    key("ब", "भ", en2[6]),
    key("ह", "ङ", en2[7]),
    key("ग", "घ", en2[8], { east = "ग़" }),
    key("द", "ध", en2[9]),
    key("ज", "झ", en2[10], { east = "ज़", west = "ज्ञ" }),
    key("ड", "ढ", { "$", "₹" }, { east = "ड़" }, { east = "ढ़" }),
    key("़", "ञ", { "€", "॰" }),
}

local row3 = { width = 0.833,
    key("ो", "ओ", en3[1]),
    key("े", "ए", en3[2], nil, { east = "ऍ" }),
    key("्", "अ", en3[3], { east = zwj, west = zwnj }, { east = "ॲ", west = "ऽ" }),
    key("ि", "इ", en3[4]),
    key("ु", "उ", en3[5]),
    key("प", "फ", en3[6], nil, { east = "फ़" }),
    key("र", "ऱ", en3[7]),
    key("क", "ख", en3[8], { east = "क़", west = "क्ष" }, { east = "ख़" }),
    key("त", "थ", en3[9], { west = "त्र" }),
    key("च", "छ", en3[10]),
    key("ट", "ठ", { "&", "@" }),
    key("ॉ", "ऑ", { "^", "%" }),
}

local row4 = {
    { label = en4[1].label, width = 0.9 }, -- Shift
    key("ृ", "ऋ", en4[2], { east = "ॄ" }, { east = "ॠ" }),
    key("ं", "ँ", en4[3], nil, { east = "ॐ" }),
    key("म", "ण", en4[4]),
    key("न", "ः", en4[5], { east = "ऩ" }),
    key("व", "ॅ", en4[6]),
    key("ल", "ळ", en4[7], nil, { east = "ऴ" }),
    key("स", "श", en4[8], nil, { west = "श्र" }),
    { "ष", derive(en_popup.cse, { north = "ष", alt_label = "ष", south = ";" }), en_popup.sec, en_popup.cse },
    key("।", "॥", { zwnj, zwj }),
    key("य", "?", { "ॐ", "ऽ" }, { east = "य़" }),
    { label = en4[9].label, width = 0.9 }, -- Backspace
}
for i = 2, #row4 - 1 do
    row4[i].width = 0.82
end

local row5 = en_keys[5]
row5[4].label = "हिन्दी" -- Spacebar

hi_keyboard.keys = { row1, row2, row3, row4, row5 }

return hi_keyboard

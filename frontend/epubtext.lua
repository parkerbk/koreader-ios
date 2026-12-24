--[[--
The plain text of an EPUB, read straight from the file, for books that aren't
open. The functions that take the files' contents have no other dependencies, so
that they can be tested.
--]]

local util = require("util")

local EpubText = {}

local MAX_FILE = 8 * 1024 * 1024
local MAX_TOTAL = 24 * 1024 * 1024

local function attribute(tag, name)
    return tag:match("[%s]" .. name .. '%s*=%s*"([^"]*)"') or tag:match("[%s]" .. name .. "%s*=%s*'([^']*)'")
end

--- Works out "a/b/../c" and percent escapes.
function EpubText.resolve(folder, href)
    href = href:gsub("#.*$", ""):gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end)
    local parts = {}
    for part in (folder .. "/" .. href):gmatch("[^/]+") do
        if part == ".." then
            table.remove(parts)
        elseif part ~= "." then
            table.insert(parts, part)
        end
    end
    return table.concat(parts, "/")
end

--- The path of the package file in META-INF/container.xml.
function EpubText.getPackagePath(container)
    for tag in container:gmatch("<[%w:]*rootfile[%s][^>]*>") do
        local path = attribute(tag, "full%-path")
        if path then return EpubText.resolve("", path) end
    end
end

--- The chapters' paths, in reading order.
function EpubText.getChapterPaths(package, package_path)
    local folder = package_path:match("^(.*)/[^/]*$") or ""
    local files = {}
    for tag in package:gmatch("<[%w:]*item[%s][^>]*>") do
        local id, href, kind = attribute(tag, "id"), attribute(tag, "href"), attribute(tag, "media%-type")
        if id and href and kind and kind:find("html") then
            files[id] = EpubText.resolve(folder, util.htmlEntitiesToUtf8(href))
        end
    end
    local paths = {}
    for tag in package:gmatch("<[%w:]*itemref[%s][^>]*>") do
        local id = attribute(tag, "idref")
        if id and files[id] and attribute(tag, "linear") ~= "no" then table.insert(paths, files[id]) end
    end
    return paths
end

--- A chapter's text, one paragraph a line.
function EpubText.toText(html)
    html = html:match("<[bB][oO][dD][yY][^>]*>(.*)$") or html
    for _, tag in ipairs({ "script", "style" }) do
        html = html:gsub("<" .. tag .. "[%s>].-</" .. tag .. "%s*>", "")
    end
    html = html:gsub("%s+", " ")
        :gsub("<[bB][rR][%s/>][^>]*>?", "\n")
        :gsub("</%s*([%w]+)%s*>", function(tag)
            tag = tag:lower()
            if tag == "p" or tag == "div" or tag == "li" or tag == "tr" or tag == "blockquote" or tag:find("^h%d$") then
                return "\n"
            end
        end)
        :gsub("<[^>]*>", "")
    local lines = {}
    for line in util.htmlEntitiesToUtf8(html):gmatch("[^\n]+") do
        line = line:gsub("^%s+", ""):gsub("%s+$", "")
        if line ~= "" then table.insert(lines, line) end
    end
    return table.concat(lines, "\n")
end

--- The whole book's text, or nil if it can't be read (not an EPUB, or locked).
function EpubText.read(path)
    local Archiver = require("ffi/archiver")
    local reader = Archiver.Reader:new()
    if not reader:open(path) then return end
    local entries = {}
    for entry in reader:iterate() do
        if entry.mode == "file" then entries[entry.path] = { index = entry.index, size = entry.size } end
    end
    local function load(name)
        local entry = name and entries[name]
        if entry and entry.size > 0 and entry.size <= MAX_FILE then return reader:extractToMemory(entry.index) end
    end
    local texts, total = {}, 0
    if not entries["META-INF/encryption.xml"] or not entries["META-INF/rights.xml"] then
        local package_path = EpubText.getPackagePath(load("META-INF/container.xml") or "")
        local package = load(package_path)
        for _, name in ipairs(package and EpubText.getChapterPaths(package, package_path) or {}) do
            local html = load(name)
            if html then
                total = total + #html
                if total > MAX_TOTAL then break end
                local text = EpubText.toText(html)
                if text ~= "" then table.insert(texts, text) end
            end
        end
    end
    reader:close()
    return #texts > 0 and table.concat(texts, "\n") or nil
end

return EpubText

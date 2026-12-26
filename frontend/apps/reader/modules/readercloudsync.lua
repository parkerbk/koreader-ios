--[[--
Keeps the open book in step with the user's other devices (see cloudsync.lua).

On opening, a newer position from another device moves the page there, with a
notice that can undo it. After that the page is never moved: a newer position
is offered instead. Highlights merge on opening and as they come in.
--]]

local BookList = require("ui/widget/booklist")
local CloudMerge = require("cloudmerge")
local CloudSync = require("cloudsync")
local Event = require("ui/event")
local EventListener = require("ui/widget/eventlistener")
local NativeScreen = require("ui/widget/nativescreen")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")
local json = require("json")
local lfs = require("libs/libkoreader-lfs")
local T = require("ffi/util").template
local _ = require("gettext")

ffi.cdef[[
void ko_ios_notice_show(const char *json, bool dark);
void ko_ios_notice_hide(void);
]]

local SAVE_DELAY_S = 4

local ReaderCloudSync = EventListener:extend{}

function ReaderCloudSync:init()
    self.save_func = function() self:save() end
    self.cloud_func = function(what, values) self:onCloud(what, values) end
end

function ReaderCloudSync:onReadSettings(config)
    -- Never read on this device, or its download was removed: take it all from iCloud.
    self.is_fresh = config:hasNot("last_xpointer") and config:hasNot("last_page") and config:hasNot("annotations")
    local sidecar = require("docsettings"):findSidecarFile(self.ui.document.file)
    self.local_time = not self.is_fresh and sidecar and lfs.attributes(sidecar, "modification") or 0
end

function ReaderCloudSync:onReaderReady()
    self.id = self.ui.doc_settings:readSetting("partial_md5_checksum")
    self.opened_at = self:getPlace()
    CloudSync:listen(self.cloud_func)
    self:begin()
end

--- Takes what's newer elsewhere. A book opened as the app starts is there
-- before iCloud is, and waits for it.
function ReaderCloudSync:begin()
    if self.ready or not CloudSync:positionsOn() then return end
    local own = CloudSync:getOwn(self.id)
    if own and own.position and not self.is_fresh then
        self.local_time = own.position.time
    end
    -- The first page is up before it moves.
    UIManager:nextTick(function()
        if self.closed or self.ready then return end
        self:mergeAnnotations()
        self:mergeStatus()
        if self:getPlace().at == self.opened_at.at then
            self:followPosition()
        else -- already reading
            self:offerPosition()
        end
        self.is_fresh = false
        self.ready = true
    end)
end

-- The position

function ReaderCloudSync:getPlace()
    if self.ui.rolling then
        return { at = self.ui.rolling:getLastProgress(), percent = self.ui.rolling:getLastPercent() }
    end
    return { at = self.ui.paging:getLastProgress(), percent = self.ui.paging:getLastPercent() }
end

local function samePlace(a, b)
    return a.at == b.at or math.abs((a.percent or 0) - (b.percent or 0)) < 0.0005
end

function ReaderCloudSync:goTo(place)
    if self.ui.link then self.ui.link:addCurrentLocationToStack() end
    if self.ui.paging and type(place.at) == "number" then
        self.ui:handleEvent(Event:new("GotoPage", math.floor(place.at)))
    elseif self.ui.rolling and type(place.at) == "string" and self.ui.document:isXPointerInDocument(place.at) then
        self.ui:handleEvent(Event:new("GotoXPointer", place.at, place.at))
    else
        self.ui:handleEvent(Event:new("GotoPercent", place.percent * 100))
    end
end

--- The newest position elsewhere, if it's newer than ours and not the same page.
function ReaderCloudSync:getNewer()
    local states = self.is_fresh and CloudSync:getAll(self.id) or CloudSync:getOthers(self.id)
    local newest = CloudMerge.newestPosition(states)
    if newest and newest.position.time > self.local_time and not samePlace(newest.position, self:getPlace()) then
        return newest
    end
end

local function percentText(position)
    return math.floor(position.percent * 100 + 0.5) .. "%"
end

function ReaderCloudSync:notice(notice, on_action)
    NativeScreen.listen("notice", function() on_action() end)
    ffi.C.ko_ios_notice_show(json.encode(notice), G_reader_settings:isTrue("night_mode"))
end

function ReaderCloudSync:followPosition()
    local newest = self:getNewer()
    if not newest then return end
    local before = self:getPlace()
    self:goTo(newest.position)
    self.local_time = newest.position.time
    self.opened_at = self:getPlace()
    if newest.device == CloudSync.device then return end -- a book that was removed and is back
    self:notice({
        text = T(_("Moved to where you left off on %1 (%2)"), newest.name, percentText(newest.position)),
        action = not self.is_fresh and _("Undo") or nil,
        symbol = "icloud",
    }, function()
        if self.closed then return end
        self:goTo(before)
        self:save()
    end)
end

function ReaderCloudSync:offerPosition()
    local newest = self:getNewer()
    if not newest or newest.position.time == self.offered then return end
    self.offered = newest.position.time
    self:notice({
        text = T(_("You were at %2 on %1"), newest.name, percentText(newest.position)),
        action = _("Go There"),
        symbol = "icloud",
        seconds = 12,
    }, function()
        if self.closed then return end
        self:goTo(newest.position)
        self.local_time = newest.position.time
        self.opened_at = self:getPlace()
    end)
end

-- Highlights, status and rating

function ReaderCloudSync:mergeAnnotations()
    local annotation = self.ui.annotation
    local own = CloudSync:getOwn(self.id)
    local states = CloudSync:getOthers(self.id)
    local deleted
    if self.is_fresh then
        deleted = own and own.deleted
        table.insert(states, own)
    else
        deleted = CloudMerge.findDeleted(own, annotation.annotations, os.date("%Y-%m-%d %H:%M:%S"))
    end
    local merged, changed = CloudMerge.annotations(annotation.annotations, deleted, states)
    if not changed then return end
    annotation.annotations = merged
    annotation:updateAnnotations(true, true)
    self.ui.doc_settings:saveSetting("annotations", merged)
    BookList.setBookInfoCacheProperty(self.ui.document.file, "has_annotations", #merged > 0)
    self.ui.view:resetHighlightBoxesCache()
    UIManager:setDirty(self.ui.dialog, "ui")
end

function ReaderCloudSync:mergeStatus()
    local own = CloudSync:getOwn(self.id)
    local newest = CloudMerge.newestStatus(self.is_fresh and CloudSync:getAll(self.id) or CloudSync:getOthers(self.id))
    if not newest or not self.is_fresh and newest.status_time <= (own and own.status_time or 0) then return end
    local summary = self.ui.doc_settings:readSetting("summary") or {}
    -- Neither is left out by accident: without them it was marked as unread, or its rating removed.
    summary.status = newest.status or "reading"
    summary.rating = newest.rating
    self.ui.doc_settings:saveSetting("summary", summary)
end

-- Writing ours

function ReaderCloudSync:save()
    UIManager:unschedule(self.save_func)
    if not self.ready or not CloudSync:positionsOn() then return end
    local own = CloudSync:getOwn(self.id) or {}
    local changes = {}

    local place = self:getPlace()
    -- Opening and closing a book isn't reading it.
    if place.percent and place.at ~= self.opened_at.at then
        self.opened_at = place
        self.local_time = os.time()
    end
    if self.local_time > 0 and place.percent
            and (not own.position or own.position.at ~= place.at or own.position.time ~= self.local_time) then
        changes.position = { at = place.at, percent = math.min(math.max(place.percent, 0), 1), time = self.local_time }
    end

    local summary = self.ui.doc_settings:readSetting("summary") or {}
    if summary.status ~= own.status or summary.rating ~= own.rating then
        changes.status = summary.status or false
        changes.rating = summary.rating or false
        changes.status_time = os.time()
    end

    local annotations = self.ui.annotation.annotations
    local deleted = CloudMerge.findDeleted(own, annotations, os.date("%Y-%m-%d %H:%M:%S"))
    local signature = {}
    for _, annotation in ipairs(annotations) do
        table.insert(signature, CloudMerge.key(annotation) .. tostring(annotation.datetime_updated))
    end
    signature = table.concat(signature, "\n")
    if signature ~= self.saved_signature then
        self.saved_signature = signature
        changes.annotations = annotations
        changes.deleted = deleted
    end

    if next(changes) then CloudSync:writeOwn(self.id, changes) end
end

function ReaderCloudSync:saveSoon()
    UIManager:unschedule(self.save_func)
    UIManager:scheduleIn(SAVE_DELAY_S, self.save_func)
end

function ReaderCloudSync:onPageUpdate()
    if self.ready then self:saveSoon() end
end
ReaderCloudSync.onPosUpdate = ReaderCloudSync.onPageUpdate
ReaderCloudSync.onAnnotationsModified = ReaderCloudSync.onPageUpdate

-- On closing, and when the app goes to the background.
function ReaderCloudSync:onSaveSettings()
    self:save()
    -- On closing this comes again once the document is gone, and the place with it.
    if self.closed or not self.id then return end
    self:noteHardcover()
end

function ReaderCloudSync:noteHardcover()
    require("hardcover").note(self.ui.doc_settings, self.id, self:getPlace().percent)
end

function ReaderCloudSync:onAppForeground()
    if self.ready and CloudSync:positionsOn() then self:offerPosition() end
end

function ReaderCloudSync:onCloud(what, values)
    if what == "status" or what == "settings" then self:begin() end
    if what ~= "changed" or not values.books[self.id] or not self.ready then return end
    if CloudSync:positionsOn() then
        self:mergeAnnotations()
        self:mergeStatus()
        self:offerPosition()
    end
end

function ReaderCloudSync:onCloseDocument()
    self:save() -- the settings are only saved after this, when it's too late
    self:noteHardcover()
    self.closed = true
    self.ready = false
    UIManager:unschedule(self.save_func)
    CloudSync:unlisten(self.cloud_func)
    ffi.C.ko_ios_notice_hide()
end

return ReaderCloudSync

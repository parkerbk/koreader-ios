--[[--
The iCloud settings sheet (platform/ios/CloudSettings.swift).
--]]

local CloudSync = require("cloudsync")
local NativeScreen = require("ui/widget/nativescreen")
local UIManager = require("ui/uimanager")
local util = require("util")

local NativeCloudSettings = {}

function NativeCloudSettings:show()
    local screen
    local function count(kind)
        local n = 0
        for _, value in pairs(CloudSync.moving) do
            if value == kind then n = n + 1 end
        end
        return n
    end
    local function snapshot()
        local in_cloud, uploading, size = 0, 0, 0
        for _, file in pairs(CloudSync.files) do
            in_cloud = in_cloud + 1
            size = size + (file.size or 0)
            if not file.uploaded then uploading = uploading + 1 end
        end
        return {
            state = CloudSync.state,
            positions = G_reader_settings:nilOrTrue("cloud_positions"),
            library = G_reader_settings:isTrue("cloud_library"),
            wifi_only = G_reader_settings:nilOrTrue("cloud_wifi_only"),
            device_name = CloudSync:getDeviceName(),
            books = in_cloud,
            size = size,
            uploading = uploading + count("up"),
            downloading = count("down"),
            waiting = util.tableSize(CloudSync.waiting),
            error = CloudSync.last_error,
            last_change = CloudSync.last_change,
        }
    end
    local cloud_func = function() screen:updateSoon() end

    local events = {}
    function events.set(values)
        local value = values.value
        if values.key == "positions" or values.key == "library" or values.key == "wifi_only" then
            G_reader_settings:saveSetting("cloud_" .. values.key, value)
            if values.key == "wifi_only" then CloudSync:retryWaiting() end
        elseif values.key == "device_name" then
            value = util.trim(value)
            G_reader_settings:saveSetting("cloud_device_name", value ~= "" and value or nil)
        end
        CloudSync:notify("settings", {})
    end
    function events.use_account()
        CloudSync:useThisAccount()
    end
    function events.sync_now()
        CloudSync:retryWaiting()
        CloudSync:notify("settings", {})
    end

    screen = NativeScreen:new{
        name = "nativecloudsettings",
        screen = "icloud",
        over_cover = true,
        snapshot = snapshot,
        on_event = function(event, values)
            if events[event] then
                events[event](values)
                screen:updateSoon()
            end
        end,
        on_close = function() CloudSync:unlisten(cloud_func) end,
    }
    CloudSync:listen(cloud_func)
    UIManager:show(screen)
end

return NativeCloudSettings

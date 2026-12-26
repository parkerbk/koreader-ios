--[[--
Whether an address is on a catalog's own server, the only one that gets its login.
--]]

local url = require("socket.url")

local PORTS = { http = "80", https = "443" }

--- @string address
-- @string root the catalog's address
-- @treturn bool on the same server, or on the same one made safer
return function(address, root)
    local a, b = url.parse(address or ""), url.parse(root or "")
    if not a or not b or not a.host or not b.host or a.host:lower() ~= b.host:lower() then return false end
    local from, to = (b.scheme or ""):lower(), (a.scheme or ""):lower()
    local from_port, to_port = b.port or PORTS[from], a.port or PORTS[to]
    if from == to then return from_port == to_port end
    return from == "http" and to == "https" and from_port == "80" and to_port == "443"
end

-- Compiles every .lua file named on stdin (relative to the current folder) to
-- LuaJIT bytecode, in place. Run by precompile-lua.sh with the host's LuaJIT.
--
-- Debug info is kept: crash logs need line numbers, user patches find upvalues
-- by name, and a few plugins look for their own folder in the source name.
local compiled, before, after = 0, 0, 0
for path in io.lines() do
    local file = assert(io.open(path, "rb"))
    local source = file:read("*a")
    file:close()
    if source:sub(1, 1) ~= "\27" then
        -- A first line starting with # is only skipped when loading a file.
        local text = source:gsub("^#[^\n]*", "")
        local chunk = assert(loadstring(text, "@" .. path))
        local bytecode = string.dump(chunk, "d")
        file = assert(io.open(path .. ".tmp", "wb"))
        assert(file:write(bytecode))
        assert(file:close())
        assert(os.rename(path .. ".tmp", path))
        compiled, before, after = compiled + 1, before + #source, after + #bytecode
    end
end
print(string.format("[precompile-lua] %s: %d files, %d KB -> %d KB", jit.version, compiled, before / 1024, after / 1024))

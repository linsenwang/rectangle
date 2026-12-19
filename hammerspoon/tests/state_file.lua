-- lua tests/state_file.lua。实际读写临时文件，模拟 JSON 和文件系统错误。
local StateFile = dofile("lib/state_file.lua")
local path = os.tmpname()
hs = { json = {
    encode = function(data) return data.json end,
    decode = function(str)
        if str == "[]" then return {} end
        if str == "42" then return 42 end
        error("mock invalid JSON")
    end,
} }

assert(StateFile.write(path, {json = "[]"}))
assert(#StateFile.read(path) == 0)
assert(not StateFile.write(path, {}))
assert(not StateFile.write(path, nil))

local rename = os.rename
os.rename = function() return nil, "rename failed" end
assert(not StateFile.write(path, {json = "42"}))
os.rename = rename
assert(not io.open(path .. ".tmp", "r"))
assert(StateFile.read(path), "替换失败后原文件仍可读")

local open = io.open
for _, step in ipairs({"open", "write", "close"}) do
    io.open = function(file, mode)
        assert(file == path .. ".tmp" and mode == "w")
        if step == "open" then return nil, step end
        return {
            write = function() if step == "write" then return nil, step end return true end,
            close = function() if step == "close" then return nil, step end return true end,
        }
    end
    local ok, err = StateFile.write(path, {json = "42"})
    io.open = open
    assert(not ok and err == step and StateFile.read(path))
end

for _, invalid in ipairs({"42", "broken"}) do
    assert(StateFile.write(path, {json = invalid}))
    assert(not StateFile.read(path))
end
assert(os.remove(path))
local data, _, code = StateFile.read(path)
assert(not data and code == 2)
print("state_file OK")

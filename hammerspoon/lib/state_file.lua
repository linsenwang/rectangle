-- 配置目录中的 JSON 状态。只在完整写入并关闭临时文件后替换旧文件。
local M = {}

function M.read(path)
    local file, err, code = io.open(path, "r")
    if not file then return nil, err, code end
    local content, problem = file:read("*a")
    file:close()
    if not content then return nil, problem end

    local ok, data = pcall(hs.json.decode, content)
    if not ok or type(data) ~= "table" then
        return nil, "无效的 JSON 状态文件"
    end
    return data
end

function M.write(path, data)
    local ok, json = pcall(hs.json.encode, data)
    if not ok or type(json) ~= "string" or json == "" then
        return nil, "JSON 编码失败"
    end

    local tmp = path .. ".tmp"
    local file, err = io.open(tmp, "w")
    if not file then return nil, err end

    local written, writeError = file:write(json)
    local closed, closeError = file:close()
    if not written or not closed then
        os.remove(tmp)
        return nil, writeError or closeError
    end

    local renamed, renameError = os.rename(tmp, path)
    if not renamed then os.remove(tmp) end
    return renamed, renameError
end

return M

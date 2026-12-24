local lib = import "lib/utils/min"

local world = lib.world

logger.log("std initialized")

--Проверка на наличие файла конфига
do
    if not file.exists(CONFIG_PATH) and not IS_STANDALONE then
        logger.log(file.read(PACK_ID .. ":resources/server_config.json") .. CONFIG_PATH)
        file.write(CONFIG_PATH, file.read(PACK_ID .. ":resources/server_config.json"))
        if IS_HEADLESS then IS_FIRST_RUN = true end
    end
end

--Загружаем конфиг
do
    local default_config = json.parse(file.read(PACK_ID .. ":resources/server_config.json"))
    CONFIG = nil

    if vc.get_project_arg("config") then
        CONFIG = json.parse(vc.get_project_arg("config"))
    else
        CONFIG = json.parse(file.read(CONFIG_PATH))
    end

    table.apply(CONFIG, default_config)

    CONFIG.game.main_world = CONFIG.game.main_world
    CONFIG.server.port = CONFIG.server.port

    if CONFIG.server.chunks_loading_distance > 255 then
        CONFIG.server.chunks_loading_distance = 255
        logger.log(
            "Chunks distance is too high. Please select a value in the range of 0-255. The current chunks distance is set to 255",
            'W')
    end
    if (CONFIG.content_loader.max_speed < 1000) then
        CONFIG.content_loader.max_speed = 1000
    end

    VIEW_DISTANCE = CONFIG.server.chunks_loading_distance
end

logger.log("config initialized")

if IS_FIRST_RUN then
    return
end

--Загружаем константы песочницы

do
    CODES = json.parse(file.read(CODES.codes_path))
    CODES = table.freeze(CODES)
end

logger.log("sandbox const initialized")

--Загружаем настройки
if IS_HEADLESS then
    local settings = {
        ["chunks_loading_distance"] = "chunks.load-distance",
        ["chunks_loading_speed"] = "chunks.load-speed"
    }

    for cname, sname in pairs(settings) do
        app.set_setting(sname, CONFIG.server[cname])
    end

    --app.set_setting("debug.do-write-lights", false)
end

--Другое
do
    RESERVED_USERNAMES = table.freeze(RESERVED_USERNAMES)
end

logger.log("settings initialized")

world.preparation_main()
logger.log("world initialized")

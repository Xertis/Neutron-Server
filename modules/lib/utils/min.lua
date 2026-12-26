local hash = import "lib/crypto/hash"
local sandbox = import "core/sandbox/methods"
local rules = import "core/sandbox/managers/rules"
local metadata = import "lib/data/metadata"
local perform_task = import "lib/flow/perform_task"


local module = {
    server = {},
    world = {},
    roles = {},
    validate = {},
    hash = hash
}

local function reset_content()
    local saved = {}

    for name, handlers in pairs(events.handlers) do
        if type(name) == "string" and name:match("^server:[^.]") then
            saved[name] = handlers
        end
    end

    app.reset_content({ "server" })

    for name, handlers in pairs(saved) do
        events.handlers[name] = handlers
    end
end

---WORLD---

function module.world.preparation_main()
    --Загружаем мир
    logger.log("Preparing world for run...")
    local packs = table.freeze_unpack(CONFIG.game.content_packs)
    local plugins = table.freeze_unpack(CONFIG.game.plugins)

    if not module.validate.plugins() then
        logger.log("Plugins should not add new content.", "E")
        error("Plugins should not add new content.")
    end

    local world_path = "user:worlds/" .. CONFIG.game.main_world

    if not file.exists(world_path .. "/world.json") then
        table.insert(packs, "server")
        reset_content()

        app.config_packs(table.merge(packs, plugins), {})

        logger.log("Creating a main world...")
        local name = CONFIG.game.main_world
        local main_world = CONFIG.game.worlds[name]
        app.new_world(
            name,
            main_world.seed,
            main_world.generator
        )

        player.create("root", ROOT_PID)
        player.set_noclip(ROOT_PID, true)
        player.set_flight(ROOT_PID, true)
        player.set_pos(ROOT_PID, 0, 262, 0)

        logger.log("Root player was created")

        local expected = 3 * (CONFIG.server.chunks_loading_distance ^ 2)
        logger.log("Loading chunks... Expected number of chunks: " .. expected)

        local start_time = time.uptime()
        local count_chunks = 0
        local last_print = 0
        while count_chunks < expected do
            app.tick()

            if ((time.uptime() - start_time) / 60) > 1 then
                logger.log("Chunk loading timeout exceeded, exiting. Try changing the chunks_loading_speed.", "W")
                break
            end

            if count_chunks - last_print > 100 then
                logger.log(string.format("Loaded: %s chunks", count_chunks))
                last_print = count_chunks
            end

            count_chunks = world.count_chunks()
        end

        logger.log(string.format("Chunks loaded successfully. %s chunks loaded", count_chunks))

        app.save_world()
        app.close_world(true)
    end
end

function module.world.open_main()
    logger.log("Discovery of the main world")
    reset_content()
    app.open_world(CONFIG.game.main_world)
    app.tick()
    metadata.load()

    do
        local world_path = "user:worlds/" .. CONFIG.game.main_world
        local player_json_path = world_path .. "/player.json"
        local player_json = json.parse(file.read(player_json_path))

        for id, _player in ipairs(player_json.players) do
            if _player.suspended == false and _player.id ~= ROOT_PID then
                logger.log(string.format("Suspend state of player \"%s\" changed to true", _player.name or "nil"))
                player.set_suspended(_player.id, true)
            end
        end
    end

    player.set_suspended(ROOT_PID, false)
    player.set_loading_chunks(ROOT_PID, true)

    player.set_noclip(ROOT_PID, true)
    player.set_flight(ROOT_PID, true)
    player.set_pos(ROOT_PID, 0, 245, 0)

    local defaults = file.read_combined_object("config/defaults.toml")

    PLAYER_ENTITY_ID = entities.def_index(defaults["player-entity"])

    for role_name, role in pairs(CONFIG.roles) do
        if role_name ~= "default_role" then
            for name, default in pairs(role.rules) do
                rules.define_if_absent(name, { default = default, level = "player" })
            end
        end
    end

    for name, default in pairs(CONFIG.game.worlds[CONFIG.game.main_world].rules or {}) do
        rules.define_if_absent(name, { default = default, level = "world" })
    end

    sandbox.init_world(CONFIG.game.main_world)
end

function module.world.close_main()
    player.set_suspended(ROOT_PID, true)

    app.close_world(true)
end

function module.roles.is_higher(role1, role2)
    if role1.priority < role2.priority then
        return true
    end

    return false
end

function module.roles.exists(role)
    return CONFIG.roles[role] and true or false
end

function module.validate.username(name)
    name = name:lower()
    local alphabet = {
        'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 'm',
        'n', 'o', 'p', 'q', 'r', 's', 't', 'u', 'v', 'w', 'x', 'y', 'z',

        'а', 'б', 'в', 'г', 'д', 'е', 'ё', 'ж', 'з', 'и', 'й', 'к', 'л', 'м',
        'н', 'о', 'п', 'р', 'с', 'т', 'у', 'ф', 'х', 'ц', 'ч', 'ш', 'щ',
        'ъ', 'ы', 'ь', 'э', 'ю', 'я'
    }

    local numbers = { '0', '1', '2', '3', '4', '5', '6', '7', '8', '9' }

    if #name > 16 then
        return false
    end

    if not table.has(alphabet, name[1]) and name[1] ~= '_' then
        return false
    end

    for i = 2, #name do
        local char = name[i]

        if not table.has(alphabet, char) and not table.has(numbers, char) then
            return false
        end
    end

    return true
end

function module.validate.plugins()
    for _, plugin in ipairs(table.freeze_unpack(CONFIG.game.plugins)) do
        local info = pack.get_info(plugin)

        if info.has_indices then
            return false
        end
    end

    return true
end

return module

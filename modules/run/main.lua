require "server:std/boot"

LAUNCH_ATTEMPTS = 1

local function main()
    import "globals"
    import "std/min"
    import "std/classes"

    if IS_RELEASE then
        logger.log("\n" .. LOGO)
    else
        logger.log("\n" .. string.multiline_concat(LOGO, DEV))
    end

    logger.log(string.format("Welcome to %s! Starting...", PROJECT_NAME))
    logger.log(string.format([[

    %s status:
        release: %s
        version: %s
    ]], PROJECT_NAME, IS_RELEASE, SERVER_VERSION))

    local lib = import "lib/utils/min"

    import "init/engine_patcher"
    import "init/server"

    if IS_FIRST_RUN and not IS_STANDALONE then
        logger.log("The first startup was detected, server has been stopped.")
        logger.log(
            "A configuration file was created on the config:server_config.json. Please configure the settings and restart.")
        return
    end

    local timeout_executor = import "lib/flow/timeout_executor"
    local server = import "net/classes/server"
    local perform_task = import "lib/flow/perform_task"

    local metadata = import "lib/data/metadata"
    local world = lib.world

    _G["/$p"] = table.copy(package.loaded)

    IS_RUNNING = true
    world.open_main()
    logger.log("world loop is started")

    if CONFIG.content_loader.enabled then
        require(PACK_ID .. ":init/content_loader").create_cache()
    end

    local save_interval = CONFIG.server.auto_save_interval * 60
    local shutdown_timeout = (CONFIG.server.shutdown_timeout or -1) * 60
    local last_time_save = 0

    time.post_runnable(function()
        logger.log("run post init")
        import "init/post"
    end)

    server = server.new(CONFIG.server.port)
    server:start_main()

    logger.log("server is started")

    timeout_executor.push(
        function()
            local today = os.date("*t")
            EVENT = nil

            for _, event in ipairs(__system_events) do
                if today.month == event.month and today.day == event.day then
                    EVENT = event
                end
            end
        end, {}, math.huge, 10
    )

    while IS_RUNNING do
        local ctime = math.round(time.uptime())
        LAST_SERVER_UPDATE = os.time()

        app.tick()
        perform_task.process()
        timeout_executor.process()

        events.emit("server:before_main_tick")

        server:tick()

        events.emit("server:main_tick")

        if ctime % save_interval == 0 and ctime - last_time_save > 1 then
            logger.log("Saving world...")
            last_time_save = ctime
            events.emit("server:save")
            metadata.save()
            app.save_world()
        end

        if ctime > shutdown_timeout and shutdown_timeout > 0 then
            metadata.save()
            IS_RUNNING = false
        end
    end

    server:stop()
    logger.log("world loop is stoped. Server is now offline.")
    logger.log("Saving and closing the world...")
    metadata.save()
    world.close_main()
end


local PROCESS_NAME = "KERNEL-BOOTLOADER"
while LAUNCH_ATTEMPTS <= 1 do
    logger.log(string.format("Launch attempt number: %s", LAUNCH_ATTEMPTS), nil, nil, PROCESS_NAME)
    LAUNCH_ATTEMPTS = LAUNCH_ATTEMPTS + 1

    local status, err = pcall(main)

    if not status then
        logger.log(string.format("Failed with an error: %s", err), nil, nil, PROCESS_NAME)
    else
        logger.log(string.format("Shutdown successfully", PROCESS_NAME), nil, nil, PROCESS_NAME)
        break
    end
end

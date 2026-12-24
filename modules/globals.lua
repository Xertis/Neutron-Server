IS_STANDALONE = vc.get_project_arg("standalone")

PACK_ID = "server"

--Конфиг
CONFIG_PATH = IS_STANDALONE and string.format(
    "user:worlds/%s/server_config.json",
    json.parse(vc.get_project_arg("config")).game.main_world
) or "config:server_config.json"

CONFIG = {} --Инициализируется в std
LAST_SERVER_UPDATE = -1

--Метадата
METADATA_PLAYERS_PATH = "world:players_data.bjson"
METADATA_SERVER_PATH = IS_STANDALONE and "world:server.bjson" or "config:server.bjson"

--Песочница
VIEW_DISTANCE = 0
VIEW_PADDING_DEFAULT = 2
PLAYER_ENTITY_ID = nil
ROOT_PID = 0
COMMAND_PREFIX = "/"

STANDING_CAMERA_OFFSET = 0.7
CROUCHING_CAMERA_OFFSET = 0.5
REACH_TOLERANCE = 0.35

CODES = {
    codes_path = "server:resources/codes.json"
}

--Аккаунты
RESERVED_USERNAMES = {
    "server",
    "root",
    "admin"
}

--Сервер
IS_RUNNING = false
IS_FIRST_RUN = false
IS_RELEASE = false
IS_HEADLESS = true
PROTOCOL_VERSION = "3.8"
API_VERSION = "2"
SERVER_OBJECT = nil
PROTOCOL_STATES = {
    Status = 0,
    Login = 1,
    Active = 2
}
SERVER_VERSION = json.parse(file.read("server:package.json")).version
PROJECT_NAME = "Neutron"
LOGO = [[

    _   __              __
   / | / /___   __  __ / /_ _____ ____   ____
  /  |/ // _ \ / / / // __// ___// __ \ / __ \
 / /|  //  __// /_/ // /_ / /   / /_/ // / / /
/_/ |_/ \___/ \____/ \__//_/    \____//_/ /_/

]]



DEV = [[

      ___
     / _ \___ _  __
    / // / -_) |/ /
   /____/\__/|___/

]]

TARGET_TPS = 20
TPS = {
    tps = 20,
    mspt = 50
}

--Прочее
USER_ICON_PATH = "user:icon.png"
DEFAULT_ICON_PATH = "server:resources/server-icon.png"
PACKS_CACHE_PATH = "export:packs_cache/"
HAPPY_NEW_YEAR = true
EVENT = nil

__system_events = {
    { month = 12, day = 31, colors = { "[#DC143C]", "[#FFFFFF]" } }
}

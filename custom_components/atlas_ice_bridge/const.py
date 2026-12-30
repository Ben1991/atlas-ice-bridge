from datetime import timedelta

DOMAIN = "atlas_ice_bridge"
PLATFORMS = ["sensor"]
SCAN_INTERVAL = timedelta(seconds=15)
CONF_PORT = "port"
CONF_PASSWORD = "password"
API_PATH = "/api/v1/state"


from __future__ import annotations

import logging
import math

from homeassistant.config_entries import ConfigEntry
from homeassistant.core import HomeAssistant
from homeassistant.helpers.update_coordinator import DataUpdateCoordinator, UpdateFailed
from homeassistant.helpers.aiohttp_client import async_get_clientsession
from homeassistant.exceptions import ConfigEntryAuthFailed
import aiohttp

from .const import API_PATH, CONF_PASSWORD, DOMAIN, PLATFORMS, SCAN_INTERVAL

_LOGGER = logging.getLogger(__name__)


async def async_setup_entry(hass: HomeAssistant, entry: ConfigEntry) -> bool:
    host = entry.data["host"]
    port = entry.data["port"]
    password = entry.options.get(CONF_PASSWORD, entry.data.get(CONF_PASSWORD, entry.data.get("token", "")))
    session = async_get_clientsession(hass)

    async def async_update_data() -> dict:
        url_host = f"[{host}]" if ":" in host else host
        base_url = f"http://{url_host}:{port}"
        auth = aiohttp.BasicAuth("bridge", password) if password else None
        try:
            async with session.get(
                f"{base_url}/api/v1/status",
                auth=auth,
                timeout=aiohttp.ClientTimeout(total=8),
            ) as response:
                if response.status == 401:
                    raise ConfigEntryAuthFailed("Bridge password was rejected")
                response.raise_for_status()
                status_payload = await response.json()
            if not isinstance(status_payload, dict) or status_payload.get("status") not in {
                "checking", "connected", "token_rejected", "unavailable"
            }:
                raise UpdateFailed("Bridge returned an invalid upstream status")
            last_successful_poll = status_payload.get("last_successful_poll", "")
            message = status_payload.get("message", "")
            if not isinstance(last_successful_poll, str) or not isinstance(message, str) or len(message) > 256:
                raise UpdateFailed("Bridge returned invalid status details")
            result = {
                "api_status": status_payload["status"],
                "api_message": message,
                "last_successful_poll": last_successful_poll,
            }
            if status_payload["status"] != "connected":
                return result
            async with session.get(
                f"{base_url}{API_PATH}",
                auth=auth,
                timeout=aiohttp.ClientTimeout(total=8),
            ) as response:
                if response.status == 401:
                    raise ConfigEntryAuthFailed("Bridge password was rejected")
                response.raise_for_status()
                payload = await response.json()
        except (aiohttp.ClientError, TimeoutError) as err:
            raise UpdateFailed(f"Could not read the local ATLAS//ICE//BRIDGE: {err}") from err
        if not isinstance(payload, dict):
            raise UpdateFailed("Bridge returned an invalid state document")
        required = ("updated_at", "now", "seconds", "bans", "ai", "community", "stages", "decoys", "attacks_7d")
        if any(key not in payload for key in required):
            raise UpdateFailed("Bridge state is missing required counters")
        numeric = ("now", "seconds", "bans", "ai", "community", "attacks_7d")
        if any(
            not isinstance(payload[key], (int, float))
            or isinstance(payload[key], bool)
            or payload[key] < 0
            or not math.isfinite(payload[key])
            for key in numeric
        ):
            raise UpdateFailed("Bridge state contains a non-numeric counter")
        stages = payload["stages"]
        if (
            not isinstance(stages, list)
            or len(stages) != 3
            or any(not isinstance(value, int) or isinstance(value, bool) or value < 0 for value in stages)
        ):
            raise UpdateFailed("Bridge state has an invalid stage counter array")
        decoys = payload["decoys"]
        if not isinstance(decoys, dict) or any(
            not isinstance(value, int) or isinstance(value, bool) or value < 0 for value in decoys.values()
        ):
            raise UpdateFailed("Bridge state has invalid decoy counters")
        payload.update(result)
        return payload

    coordinator = DataUpdateCoordinator(
        hass,
        logger=_LOGGER,
        name=f"ATLAS//ICE//BRIDGE {host}",
        update_method=async_update_data,
        update_interval=SCAN_INTERVAL,
    )
    await coordinator.async_config_entry_first_refresh()
    hass.data.setdefault(DOMAIN, {})[entry.entry_id] = coordinator
    await hass.config_entries.async_forward_entry_setups(entry, PLATFORMS)
    return True


async def async_migrate_entry(hass: HomeAssistant, entry: ConfigEntry) -> bool:
    if entry.version == 1:
        data = dict(entry.data)
        if "token" in data:
            data[CONF_PASSWORD] = data.pop("token")
        else:
            data.setdefault(CONF_PASSWORD, "")
        hass.config_entries.async_update_entry(entry, data=data, version=2)
    return True


async def async_unload_entry(hass: HomeAssistant, entry: ConfigEntry) -> bool:
    unloaded = await hass.config_entries.async_unload_platforms(entry, PLATFORMS)
    if unloaded:
        hass.data[DOMAIN].pop(entry.entry_id)
    return unloaded


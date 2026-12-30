from __future__ import annotations

import voluptuous as vol

from homeassistant import config_entries
from homeassistant.const import CONF_HOST
from .const import CONF_PORT, CONF_TOKEN, DOMAIN


class AtlasBridgeFlow(config_entries.ConfigFlow, domain=DOMAIN):
    VERSION = 1

    async def async_step_zeroconf(self, discovery_info):
        self._discovered_host = discovery_info.host
        self._discovered_port = int(discovery_info.port)
        await self.async_set_unique_id(f"{self._discovered_host}:{self._discovered_port}")
        self._abort_if_unique_id_configured()
        self.context["title_placeholders"] = {"host": self._discovered_host}
        return await self.async_step_credentials()

    async def async_step_user(self, user_input=None):
        errors = {}
        if user_input is not None:
            self._discovered_host = user_input[CONF_HOST].strip()
            self._discovered_port = int(user_input[CONF_PORT])
            await self.async_set_unique_id(f"{self._discovered_host}:{self._discovered_port}")
            self._abort_if_unique_id_configured()
            self._token = user_input[CONF_TOKEN]
            return self.async_create_entry(
                title=f"ATLAS//ICE//BRIDGE ({self._discovered_host})",
                data={"host": self._discovered_host, "port": self._discovered_port, "token": self._token},
            )
        return self.async_show_form(
            step_id="user",
            data_schema=vol.Schema(
                {
                    vol.Required(CONF_HOST): str,
                    vol.Required(CONF_PORT, default=8091): vol.Coerce(int),
                    vol.Required(CONF_TOKEN): str,
                }
            ),
            errors=errors,
        )

    async def async_step_credentials(self, user_input=None):
        if user_input is not None:
            return self.async_create_entry(
                title=f"ATLAS//ICE//BRIDGE ({self._discovered_host})",
                data={
                    "host": self._discovered_host,
                    "port": self._discovered_port,
                    "token": user_input[CONF_TOKEN],
                },
            )
        return self.async_show_form(
            step_id="credentials",
            data_schema=vol.Schema({vol.Required(CONF_TOKEN): str}),
            description_placeholders={"host": self._discovered_host},
        )



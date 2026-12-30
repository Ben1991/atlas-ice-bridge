from __future__ import annotations

import ipaddress

import voluptuous as vol

from homeassistant import config_entries
from homeassistant.const import CONF_HOST
from .const import CONF_PASSWORD, CONF_PORT, DOMAIN


class AtlasBridgeFlow(config_entries.ConfigFlow, domain=DOMAIN):
    VERSION = 2

    async def async_step_zeroconf(self, discovery_info):
        try:
            address = ipaddress.ip_address(discovery_info.host)
        except ValueError:
            return self.async_abort(reason="invalid_discovered_host")
        if not (address.is_private or address.is_loopback or address.is_link_local):
            return self.async_abort(reason="invalid_discovered_host")
        self._discovered_host = address.compressed
        self._discovered_port = int(discovery_info.port)
        await self.async_set_unique_id(f"{self._discovered_host}:{self._discovered_port}")
        self._abort_if_unique_id_configured()
        self.context["title_placeholders"] = {"host": self._discovered_host}
        return await self.async_step_credentials()

    async def async_step_user(self, user_input=None):
        errors = {}
        if user_input is not None:
            try:
                address = ipaddress.ip_address(user_input[CONF_HOST].strip())
            except ValueError:
                errors[CONF_HOST] = "invalid_host"
            else:
                if not (address.is_private or address.is_loopback or address.is_link_local):
                    errors[CONF_HOST] = "invalid_host"
                else:
                    self._discovered_host = address.compressed
            if errors:
                return self.async_show_form(
                    step_id="user",
                    data_schema=vol.Schema(
                        {
                            vol.Required(CONF_HOST): str,
                            vol.Required(CONF_PORT, default=8091): vol.All(vol.Coerce(int), vol.Range(min=1, max=65535)),
                            vol.Optional(CONF_PASSWORD, default=""): str,
                        }
                    ),
                    errors=errors,
                )
            self._discovered_port = int(user_input[CONF_PORT])
            password = user_input.get(CONF_PASSWORD, "")
            if password and len(password) < 16:
                return self.async_show_form(
                    step_id="user",
                    data_schema=vol.Schema(
                        {
                            vol.Required(CONF_HOST): str,
                            vol.Required(CONF_PORT, default=8091): vol.All(vol.Coerce(int), vol.Range(min=1, max=65535)),
                            vol.Optional(CONF_PASSWORD, default=""): str,
                        }
                    ),
                    errors={CONF_PASSWORD: "password_too_short"},
                )
            await self.async_set_unique_id(f"{self._discovered_host}:{self._discovered_port}")
            self._abort_if_unique_id_configured()
            return self.async_create_entry(
                title=f"ATLAS//ICE//BRIDGE ({self._discovered_host})",
                data={"host": self._discovered_host, "port": self._discovered_port, CONF_PASSWORD: password},
            )
        return self.async_show_form(
            step_id="user",
            data_schema=vol.Schema(
                {
                    vol.Required(CONF_HOST): str,
                    vol.Required(CONF_PORT, default=8091): vol.All(vol.Coerce(int), vol.Range(min=1, max=65535)),
                    vol.Optional(CONF_PASSWORD, default=""): str,
                }
            ),
            errors=errors,
        )

    async def async_step_credentials(self, user_input=None):
        if user_input is not None:
            password = user_input.get(CONF_PASSWORD, "")
            if password and len(password) < 16:
                return self.async_show_form(
                    step_id="credentials",
                    data_schema=vol.Schema({vol.Optional(CONF_PASSWORD, default=""): str}),
                    errors={CONF_PASSWORD: "password_too_short"},
                    description_placeholders={"host": self._discovered_host},
                )
            return self.async_create_entry(
                title=f"ATLAS//ICE//BRIDGE ({self._discovered_host})",
                data={
                    "host": self._discovered_host,
                    "port": self._discovered_port,
                    CONF_PASSWORD: password,
                },
            )
        return self.async_show_form(
            step_id="credentials",
            data_schema=vol.Schema({vol.Optional(CONF_PASSWORD, default=""): str}),
            description_placeholders={"host": self._discovered_host},
        )

    async def async_step_reconfigure(self, user_input=None):
        entry = self._get_reconfigure_entry()
        if user_input is not None:
            password = user_input.get(CONF_PASSWORD, "")
            if password and len(password) < 16:
                return self.async_show_form(
                    step_id="reconfigure",
                    data_schema=vol.Schema({vol.Optional(CONF_PASSWORD, default=""): str}),
                    errors={CONF_PASSWORD: "password_too_short"},
                )
            return self.async_update_reload_and_abort(
                entry,
                data_updates={CONF_PASSWORD: password},
                reason="reconfigure_successful",
            )
        return self.async_show_form(
            step_id="reconfigure",
            data_schema=vol.Schema({vol.Optional(CONF_PASSWORD, default=""): str}),
        )

    async def async_step_reauth(self, user_input=None):
        return await self.async_step_reauth_confirm(user_input)

    async def async_step_reauth_confirm(self, user_input=None):
        entry = self._get_reauth_entry()
        if user_input is not None:
            password = user_input.get(CONF_PASSWORD, "")
            if password and len(password) < 16:
                return self.async_show_form(
                    step_id="reauth_confirm",
                    data_schema=vol.Schema({vol.Optional(CONF_PASSWORD, default=""): str}),
                    errors={CONF_PASSWORD: "password_too_short"},
                )
            return self.async_update_reload_and_abort(
                entry,
                data_updates={CONF_PASSWORD: password},
                reason="reauth_successful",
            )
        return self.async_show_form(
            step_id="reauth_confirm",
            data_schema=vol.Schema({vol.Optional(CONF_PASSWORD, default=""): str}),
        )



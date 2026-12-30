from __future__ import annotations

from homeassistant.components.sensor import SensorDeviceClass, SensorEntity
from homeassistant.helpers.device_registry import DeviceInfo
from homeassistant.helpers.entity import EntityCategory
from homeassistant.util import dt as dt_util
from homeassistant.helpers.update_coordinator import CoordinatorEntity

from .const import DOMAIN

class BridgeEntity(CoordinatorEntity):
    """Base entity that registers every sensor on the Bridge device."""

    def __init__(self, coordinator, entry):
        super().__init__(coordinator, entry)
        self._attr_device_info = DeviceInfo(
            identifiers={(DOMAIN, entry.unique_id)},
            name="ATLAS//ICE//BRIDGE",
            manufacturer="Ben1991",
            model="Local telemetry bridge",
        )


STATIC_SENSORS = {
    "now": ("Open tarpit connections", "count", "measurement"),
    "seconds": ("Attacker time in traps", "s", "total_increasing"),
    "bans": ("Bans", "count", "total_increasing"),
    "ai": ("AI shell sessions", "count", "total_increasing"),
    "community": ("Community addresses", "count", "measurement"),
    "stage_tarpit": ("Tarpit stage events", "count", "total_increasing"),
    "stage_decoy": ("Decoy and shell stage events", "count", "total_increasing"),
    "stage_ban": ("Ban stage events", "count", "total_increasing"),
    "attacks_7d": ("Attacks in the last 7 days", "count", "measurement"),
}


async def async_setup_entry(hass, entry, async_add_entities):
    coordinator = hass.data[DOMAIN][entry.entry_id]
    async_add_entities(
        [BridgeSensor(coordinator, entry, key) for key in STATIC_SENSORS]
        + [BridgeStatusSensor(coordinator, entry), BridgeHeartbeatSensor(coordinator, entry)]
    )
    known_decoys = set()

    def add_decoy_sensors():
        new_decoys = set(coordinator.data.get("decoys", {})) - known_decoys
        if new_decoys:
            known_decoys.update(new_decoys)
            async_add_entities([DecoyHitSensor(coordinator, entry, decoy) for decoy in sorted(new_decoys)])

    add_decoy_sensors()
    entry.async_on_unload(coordinator.async_add_listener(add_decoy_sensors))


class BridgeSensor(BridgeEntity, SensorEntity):
    _attr_has_entity_name = True

    def __init__(self, coordinator, entry, key):
        super().__init__(coordinator, entry)
        self.key = key
        self._attr_unique_id = f"{entry.entry_id}_{key}"
        self._attr_name, self._attr_native_unit_of_measurement, self._attr_state_class = STATIC_SENSORS[key]

    @property
    def native_value(self):
        if self.key.startswith("stage_"):
            index = {"stage_tarpit": 0, "stage_decoy": 1, "stage_ban": 2}[self.key]
            return self.coordinator.data.get("stages", [0, 0, 0])[index]
        return self.coordinator.data.get(self.key)

    @property
    def available(self):
        return super().available and self.coordinator.data.get("api_status") == "connected"


class DecoyHitSensor(BridgeEntity, SensorEntity):
    _attr_has_entity_name = True
    _attr_native_unit_of_measurement = "count"
    _attr_state_class = "total_increasing"

    def __init__(self, coordinator, entry, decoy):
        super().__init__(coordinator, entry)
        self.decoy = decoy
        self._attr_unique_id = f"{entry.entry_id}_decoy_{decoy}_hits"
        self._attr_name = f"{decoy} hits"

    @property
    def native_value(self):
        if self.coordinator.data.get("api_status") != "connected":
            return None
        return self.coordinator.data.get("decoys", {}).get(self.decoy, 0)

    @property
    def available(self):
        return super().available and self.coordinator.data.get("api_status") == "connected"


class BridgeStatusSensor(BridgeEntity, SensorEntity):
    _attr_has_entity_name = True
    _attr_name = "ATLAS API status"
    _attr_entity_category = EntityCategory.DIAGNOSTIC
    _attr_icon = "mdi:lan-connect"
    _attr_device_class = SensorDeviceClass.ENUM
    _attr_options = ["Checking", "Connected", "Token rejected", "Unavailable"]

    def __init__(self, coordinator, entry):
        super().__init__(coordinator, entry)
        self._attr_unique_id = f"{entry.entry_id}_api_status"

    @property
    def native_value(self):
        return {
            "checking": "Checking",
            "connected": "Connected",
            "token_rejected": "Token rejected",
            "unavailable": "Unavailable",
        }.get(self.coordinator.data.get("api_status"), "Unavailable")

    @property
    def extra_state_attributes(self):
        return {"message": self.coordinator.data.get("api_message", "")}


class BridgeHeartbeatSensor(BridgeEntity, SensorEntity):
    _attr_has_entity_name = True
    _attr_name = "Last successful ATLAS poll"
    _attr_entity_category = EntityCategory.DIAGNOSTIC
    _attr_device_class = SensorDeviceClass.TIMESTAMP
    _attr_icon = "mdi:heart-pulse"

    def __init__(self, coordinator, entry):
        super().__init__(coordinator, entry)
        self._attr_unique_id = f"{entry.entry_id}_last_successful_poll"

    @property
    def native_value(self):
        timestamp = self.coordinator.data.get("last_successful_poll", "")
        return dt_util.parse_datetime(timestamp) if timestamp else None


from __future__ import annotations

from homeassistant.components.sensor import SensorEntity
from homeassistant.helpers.update_coordinator import CoordinatorEntity

from .const import DOMAIN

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
    async_add_entities([BridgeSensor(coordinator, entry, key) for key in STATIC_SENSORS])
    known_decoys = set()

    def add_decoy_sensors():
        new_decoys = set(coordinator.data.get("decoys", {})) - known_decoys
        if new_decoys:
            known_decoys.update(new_decoys)
            async_add_entities([DecoyHitSensor(coordinator, entry, decoy) for decoy in sorted(new_decoys)])

    add_decoy_sensors()
    entry.async_on_unload(coordinator.async_add_listener(add_decoy_sensors))


class BridgeSensor(CoordinatorEntity, SensorEntity):
    _attr_has_entity_name = True

    def __init__(self, coordinator, entry, key):
        super().__init__(coordinator)
        self.key = key
        self._attr_unique_id = f"{entry.entry_id}_{key}"
        self._attr_name, self._attr_native_unit_of_measurement, self._attr_state_class = STATIC_SENSORS[key]

    @property
    def native_value(self):
        if self.key.startswith("stage_"):
            index = {"stage_tarpit": 0, "stage_decoy": 1, "stage_ban": 2}[self.key]
            return self.coordinator.data.get("stages", [0, 0, 0])[index]
        return self.coordinator.data.get(self.key)


class DecoyHitSensor(CoordinatorEntity, SensorEntity):
    _attr_has_entity_name = True
    _attr_native_unit_of_measurement = "count"
    _attr_state_class = "total_increasing"

    def __init__(self, coordinator, entry, decoy):
        super().__init__(coordinator)
        self.decoy = decoy
        self._attr_unique_id = f"{entry.entry_id}_decoy_{decoy}_hits"
        self._attr_name = f"{decoy} hits"

    @property
    def native_value(self):
        return self.coordinator.data.get("decoys", {}).get(self.decoy, 0)


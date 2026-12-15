"""Monitor group telegrams received from the EIBPORT."""

import asyncio
from datetime import datetime
from functools import partial
import json
import logging
from pathlib import Path
from tempfile import NamedTemporaryFile

from xknx import XKNX
from xknx.dpt import DPTBase, DPTSceneControl
from xknx.exceptions import ConversionError, CouldNotParseTelegram
from xknx.io import ConnectionConfig, ConnectionType
from xknx.telegram import GroupAddress, Telegram
from xknx.telegram.apci import GroupValueResponse, GroupValueWrite
from xknx.typing import DPTParsable


GATEWAY_IP = "192.168.178.26"
SCENE_ADDRESS = GroupAddress("0/0/1")
PROJECT_PATH = Path(__file__).parent.parent / "knx" / "Bohnapfelweg.json"
LOG_PATH: Path | None = None


def load_project(path: Path) -> tuple[dict[str, str], dict[str, str], dict[str, DPTParsable]]:
    """Load project names and supported, explicitly assigned datapoint types."""
    with path.open(encoding="utf-8") as file:
        project = json.load(file)
    devices = {address: device["name"] for address, device in project["devices"].items()}
    groups = {address: group["name"] for address, group in project["group_addresses"].items()}
    dpts: dict[str, DPTParsable] = {}
    for address, group in project["group_addresses"].items():
        dpt = group["dpt"]
        if dpt is None or dpt["sub"] is None:
            continue
        if DPTBase.parse_transcoder(dpt) is None:
            logging.warning("Unsupported DPT %s for group %s; retaining raw value", dpt, address)
            continue
        dpts[address] = dpt
    return devices, groups, dpts


def create_log_file(directory: Path) -> Path:
    """Create a unique, timestamped log for this monitor run."""
    timestamp = datetime.now().astimezone().strftime("%Y-%m-%d_%H-%M-%S-%f")
    with NamedTemporaryFile(
        mode="w", encoding="utf-8", prefix=f"bus-monitor-{timestamp}-",
        suffix=".log", dir=directory, delete=False,
    ) as log:
        return Path(log.name)


def record(message: str) -> None:
    """Append an event to the log and print it."""
    if LOG_PATH is None:
        raise RuntimeError("The monitor log has not been initialized")
    timestamp = datetime.now().astimezone().isoformat(timespec="milliseconds")
    line = f"{timestamp} {message}"
    with LOG_PATH.open("a", encoding="utf-8") as log:
        log.write(line + "\n")
    print(line, flush=True)


def on_telegram(
    telegram: Telegram, *, devices: dict[str, str], groups: dict[str, str]
) -> None:
    """Record group telegrams without sending anything to the bus."""
    payload = telegram.payload
    description = type(payload).__name__
    if isinstance(payload, (GroupValueWrite, GroupValueResponse)) and (
        telegram.destination_address == SCENE_ADDRESS
    ):
        try:
            scene = DPTSceneControl.from_knx(payload.value)
            raw = payload.value.value[0]
            description += (
                f" raw={raw} scene={scene.scene_number}"
                f" action={'learn' if scene.learn else 'recall'}"
            )
        except (ConversionError, CouldNotParseTelegram, ValueError, TypeError, IndexError) as error:
            description += f" payload={payload.value} decode_error={error}"
    elif isinstance(payload, (GroupValueWrite, GroupValueResponse)):
        description += f" payload={payload.value}"
    source = str(telegram.source_address)
    destination = str(telegram.destination_address)
    source_name = json.dumps(devices.get(source) or "unknown", ensure_ascii=False)
    group_name = json.dumps(groups.get(destination) or "unknown", ensure_ascii=False)
    decoded = (
        f" decoded={json.dumps(str(telegram.decoded_data), ensure_ascii=False)}"
        if telegram.decoded_data is not None
        else ""
    )
    record(
        f"source={source} group={destination} {description}"
        f" source_name={source_name} group_name={group_name}{decoded}"
    )


async def main() -> None:
    devices, groups, dpts = load_project(PROJECT_PATH)
    config = ConnectionConfig(
        connection_type=ConnectionType.TUNNELING,
        gateway_ip=GATEWAY_IP,
    )
    xknx = XKNX(
        connection_config=config,
        connection_state_changed_cb=lambda state: record(f"Connection: {state.name}"),
    )
    xknx.group_address_dpt.set(dpts)
    xknx.telegram_queue.register_telegram_received_cb(
        partial(on_telegram, devices=devices, groups=groups)
    )
    async with xknx:
        record("Listening for group telegrams. Press Ctrl+C to stop.")
        await asyncio.Event().wait()


if __name__ == "__main__":
    logging.basicConfig(level=logging.WARNING)
    LOG_PATH = create_log_file(Path(__file__).parent)
    try:
        record(f"Starting group telegram monitor; log: {LOG_PATH}")
        asyncio.run(main())
    except KeyboardInterrupt:
        record("Stopped.")

"""Focused tests for group telegram output."""

import asyncio
from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from xknx.dpt import DPTArray, DPTBinary
from xknx.core import GroupAddressDPT
from xknx.telegram import GroupAddress, IndividualAddress, Telegram
from xknx.telegram.apci import GroupValueRead, GroupValueWrite

from monitor_bus import PROJECT_PATH, create_log_file, load_project, main, on_telegram


class BusMonitorTests(unittest.TestCase):
    def setUp(self):
        self.temp_dir = TemporaryDirectory()
        self.addCleanup(self.temp_dir.cleanup)
        self.log_path = Path(self.temp_dir.name) / "scenes.log"
        log_path_patch = patch("monitor_bus.LOG_PATH", self.log_path)
        log_path_patch.start()
        self.addCleanup(log_path_patch.stop)
        self.devices, self.groups, self.dpts = load_project(PROJECT_PATH)
        self.decoder = GroupAddressDPT()
        self.decoder.set(self.dpts)

    def output_for(self, payload, address="0/0/1", source="1.1.1"):
        telegram = Telegram(
            source_address=IndividualAddress(source),
            destination_address=GroupAddress(address),
            payload=payload,
        )
        self.decoder.set_decoded_data(telegram)
        output = StringIO()
        with redirect_stdout(output):
            on_telegram(telegram, devices=self.devices, groups=self.groups)
        return output.getvalue()

    def test_recall_and_learn_values(self):
        recall = self.output_for(GroupValueWrite(DPTArray((6,))))
        self.assertIn("group=0/0/1 GroupValueWrite raw=6 scene=7 action=recall", recall)
        learn = self.output_for(GroupValueWrite(DPTArray((134,))))
        self.assertIn("raw=134 scene=7 action=learn", learn)

    def test_group_read_has_no_scene_value(self):
        output = self.output_for(GroupValueRead())
        self.assertIn("group=0/0/1 GroupValueRead", output)
        self.assertNotIn("scene=", output)

    def test_records_telegrams_to_console_and_appends_to_file(self):
        first = self.output_for(GroupValueWrite(DPTArray((6,))))
        second = self.output_for(GroupValueWrite(DPTArray((12,))))
        self.assertEqual(self.log_path.read_text(encoding="utf-8"), first + second)

    def test_other_group_values_are_logged_without_scene_decoding(self):
        output = self.output_for(GroupValueWrite(DPTArray((42,))), "1/5/5")
        self.assertIn("group=1/5/5 GroupValueWrite", output)
        self.assertIn('value="[0x2a]"', output)
        self.assertNotIn("scene=", output)
        binary = self.output_for(GroupValueWrite(DPTBinary(1)), "1/1/1")
        self.assertIn('value="1"', binary)

    def test_project_names_and_decoded_values_keep_raw_payload(self):
        output = self.output_for(GroupValueWrite(DPTArray((255,))), "1/0/4", "1.1.8")
        self.assertIn('source=1.1.8 group=1/0/4', output)
        self.assertIn('source_name="STEINEL Control Pro"', output)
        self.assertIn('group_name="HUE_HELLIGKEIT"', output)
        self.assertIn('decoded="100 % (DPTScaling (5.001))"', output)
        self.assertIn('value="[0xff]"', output)

    def test_unknown_and_incomplete_dpt_keep_raw_values(self):
        unknown = self.output_for(GroupValueWrite(DPTArray((1,))), "15/7/255", "15.15.255")
        self.assertIn('source_name="unknown" group_name="unknown"', unknown)
        self.assertIn('value="[0x1]"', unknown)
        self.assertNotIn("decoded=", unknown)
        incomplete = self.output_for(GroupValueWrite(DPTArray((7, 208))), "0/0/2")
        self.assertIn('group_name="FARBTEMPERATUR_DALI_ZENTRAL"', incomplete)
        self.assertIn('value="[0x7,0xd0]"', incomplete)
        self.assertNotIn("decoded=", incomplete)

    def test_invalid_scene_payload_is_logged(self):
        output = self.output_for(GroupValueWrite(DPTBinary(1)))
        self.assertIn('group=0/0/1 GroupValueWrite payload=', output)
        self.assertIn("decode_error=", output)

    def test_unsupported_dpt_is_reported(self):
        project = {
            "devices": {},
            "group_addresses": {
                "1/0/1": {"name": "Example", "dpt": {"main": 999, "sub": 1}}
            },
        }
        path = Path(self.temp_dir.name) / "project.json"
        path.write_text(json.dumps(project), encoding="utf-8")
        with self.assertLogs(level="WARNING") as logs:
            _, groups, dpts = load_project(path)
        self.assertEqual(groups["1/0/1"], "Example")
        self.assertNotIn("1/0/1", dpts)
        self.assertIn("Unsupported DPT", logs.output[0])

    def test_each_run_gets_a_separate_timestamped_log(self):
        directory = Path(self.temp_dir.name)
        first = create_log_file(directory)
        first.write_text("previous capture\n", encoding="utf-8")
        second = create_log_file(directory)
        self.assertNotEqual(first, second)
        self.assertRegex(first.name, r"^bus-monitor-\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}-\d{6}-.+\.log$")
        self.assertEqual(first.read_text(encoding="utf-8"), "previous capture\n")
        self.assertEqual(second.read_text(encoding="utf-8"), "")


class MonitorRegistrationTests(unittest.IsolatedAsyncioTestCase):
    async def test_registers_without_group_filter(self):
        with patch("monitor_bus.XKNX") as xknx_class, patch("monitor_bus.record"):
            with self.assertRaises(TimeoutError):
                await asyncio.wait_for(main(), timeout=0.05)
            callback = xknx_class.return_value.telegram_queue.register_telegram_received_cb.call_args
            self.assertEqual(len(callback.args), 1)
            self.assertEqual(callback.kwargs, {})
            self.assertIs(callback.args[0].func, on_telegram)
            self.assertIn("1/0/4", xknx_class.return_value.group_address_dpt.set.call_args.args[0])


if __name__ == "__main__":
    unittest.main()

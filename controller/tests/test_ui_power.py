import asyncio
from unittest.mock import AsyncMock, patch

import test_display


class PowerTests(test_display.DisplayTests):
    async def test_only_allowlisted_power_commands_are_scheduled(self):
        for action, command in (("restart", "reboot"), ("shutdown", "poweroff")):
            process = AsyncMock()
            process.wait.return_value = 0
            with patch("sparc_controller.display.asyncio.create_subprocess_exec", return_value=process) as run:
                status, reply = await self.post("/api/power", {"action": action})
            self.assertEqual(status, 200, reply)
            self.assertEqual(reply["actionResult"], {"power": action})
            run.assert_awaited_once_with(
                "/usr/bin/systemd-run", "--quiet", "--collect", "--on-active=2s",
                "/usr/bin/systemctl", command,
                stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.DEVNULL)

    async def test_power_rejects_invalid_and_cross_origin_requests_without_execution(self):
        with patch("sparc_controller.display.asyncio.create_subprocess_exec") as run:
            for body in ({}, {"action": "reboot"}, {"action": "restart", "command": "anything"}, {"action": []}):
                self.assertEqual((await self.post("/api/power", body))[0], 400)
            self.assertEqual((await self.post("/api/power", {"action": "restart"}, {"Origin": "https://example.com"}))[0], 403)
            self.assertEqual((await self.request("GET", "/api/power"))[0], 404)
            run.assert_not_called()

    async def test_failed_power_schedule_is_reported(self):
        process = AsyncMock()
        process.wait.return_value = 1
        with patch("sparc_controller.display.asyncio.create_subprocess_exec", return_value=process):
            status, reply = await self.post("/api/power", {"action": "restart"})
        self.assertEqual(status, 400)
        self.assertIn("could not schedule", reply["error"])

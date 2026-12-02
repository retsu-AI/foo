"""Acceptance tests driven through real PTYs and redirected stdio."""

import argparse
import base64
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "platform-terminal"))
from pty_driver import TerminalPeer, TIMEOUT

IS_WINDOWS = os.name == "nt"


class NativeScenarios(unittest.TestCase):
    native_binary = None
    tui_binary = None
    artifacts = None

    def peer(self, binary, *args, columns=80, rows=18, environment=None, stderr_pipe=False):
        peer = TerminalPeer([binary, *args], columns, rows, environment, stderr_pipe)

        def close():
            peer.close()
            if self.artifacts:
                self.artifacts.mkdir(parents=True, exist_ok=True)
                (self.artifacts / f"{self._testMethodName}.vt").write_bytes(peer.capture())

        self.addCleanup(close)
        return peer

    def restored(self, peer, code=0):
        self.assertEqual(peer.wait(), code, peer.capture()[-1000:])
        if not IS_WINDOWS:
            self.assertEqual(peer.device.current_mode(), peer.device.original, "terminal attributes changed after exit")

    def tui(self, *arguments, columns=80, rows=18):
        peer = self.peer(self.tui_binary, *arguments, columns=columns, rows=rows)
        peer.expect("Ready")
        if not IS_WINDOWS:
            self.assertFalse(peer.device.mode_restored(), "TUI did not enter raw mode")
        return peer

    def quit(self, peer, key=b"\x04"):
        peer.send(key)
        self.restored(peer)
        if not IS_WINDOWS:
            peer.expect(b"\x1b[?2004l")
            peer.expect(b"\x1b[?1049l")

    def assertColored(self, peer, text, sgr, start):
        """`text` is drawn with SGR `sgr` after `start`. ConPTY re-encodes and drops SGR it considers
        redundant, so on Windows only the text is checked."""
        offset = peer.expect(text, start=start)
        if IS_WINDOWS:
            return
        colors = re.findall(rb"\x1b\[([0-9;]*)m", peer.capture()[start:offset])
        self.assertEqual(colors[-1:], [str(sgr).encode()], peer.capture()[offset - 200:offset])

    def submit(self, peer, prompt):
        start = peer.mark()
        peer.send(prompt + "\r")
        return start

    def test_native_unicode_input_and_resize(self):
        peer = self.peer(self.native_binary, "read", columns=70, rows=13)
        peer.expect("ready 70 13")
        peer.resize(44, 8)
        peer.expect("size 44 8")
        data = "e\u0301界"
        peer.send(data)
        deadline = time.monotonic() + TIMEOUT
        while time.monotonic() < deadline:
            writes = re.findall(rb"input ([0-9a-f]+)", peer.capture())
            received = bytes.fromhex(b"".join(writes).decode("ascii"))
            if data.encode() in received:
                break
            time.sleep(0.025)
        else:
            self.fail(f"the native reader lost UTF-8 input: {peer.capture()[-600:]!r}")
        peer.send(b"\x04")
        self.restored(peer)
        peer.expect("exit")

    def test_native_restore_after_controlled_error(self):
        peer = self.peer(self.native_binary, "error")
        peer.expect("ready")
        peer.send("!")
        peer.expect("error")
        self.restored(peer)

    def test_native_restore_after_signal(self):
        peer = self.peer(self.native_binary, "signal" if IS_WINDOWS else "read")
        peer.expect("ready")
        if IS_WINDOWS:
            peer.send("!")
        else:
            peer.device.terminate()
        peer.expect("terminated")
        self.restored(peer)

    @unittest.skipIf(IS_WINDOWS, "Unix PTY hangup closes the master")
    def test_native_disconnect(self):
        peer = self.peer(self.native_binary, "eof", stderr_pipe=True)
        peer.expect("ready")
        self.assertEqual(peer.disconnect(), 0)
        self.assertEqual(peer.device.process.stderr.read(), b"eof\n")

    def test_native_non_tty_does_not_write_escapes(self):
        result = subprocess.run(
            [self.native_binary], input=b"", capture_output=True, timeout=TIMEOUT, check=True,
        )
        self.assertEqual(result.stdout.strip(), b"fallback")
        self.assertEqual(result.stderr, b"")

    def test_tui_unicode_editing_and_history(self):
        peer = self.tui()
        start = peer.mark()
        peer.send("wide界 e\u0301👩‍💻")
        peer.expect("wide界", start=start)
        peer.send(b"\x7f\x7f")
        peer.send("x\r")
        peer.expect("answer: wide界 x", start=start)
        peer.expect("Completed", start=start)
        start = self.submit(peer, "history")
        peer.expect("history: 1 previous prompts", start=start)
        self.quit(peer)

    def test_tui_bracketed_multiline_paste(self):
        peer = self.tui()
        start = peer.mark()
        for block in [b"\x1b[2", b"00~alpha\r\n", "βeta".encode(), b"\x1b[20", b"1~"]:
            peer.send(block)
        peer.expect("alpha", start=start)
        peer.expect("βeta", start=start)
        self.assertNotIn(b"answer: alpha", peer.capture()[start:])
        peer.send("\r")
        peer.expect("answer: alpha", start=start)
        peer.expect("Completed", start=start)
        self.quit(peer)

    def test_tui_late_cancel_repeats_and_recovers(self):
        peer = self.tui()
        start = self.submit(peer, "slow")
        peer.expect("slow chunk 1", start=start)
        peer.send(b"\x03\x03\x03")
        peer.expect("Cancelled", start=start)
        peer.send(b"\x03")
        start = self.submit(peer, "again")
        peer.expect("answer: again", start=start)
        peer.expect("Completed", start=start)
        self.quit(peer)

    @unittest.skipIf(IS_WINDOWS, "this fixture spells Ctrl+Enter as xterm enhanced input")
    def test_tui_remapped_binding_and_multiline_edit(self):
        peer = self.tui("--keys")
        start = peer.mark()
        peer.send("alpha\rbeta")
        peer.expect("beta", start=start)
        self.assertNotIn(b"answer: alpha", peer.capture()[start:])
        peer.send(b"\x1b[13;5u")
        peer.expect("answer: alpha", start=start)
        peer.expect("Completed", start=start)
        self.quit(peer, b"\x03")

    @unittest.skipIf(IS_WINDOWS, "uses a Unix PTY output-pressure fixture")
    def test_tui_cancel_while_output_is_backed_up(self):
        with tempfile.TemporaryDirectory(prefix="foo-tui-pressure-") as directory:
            marker = Path(directory) / "worker"
            peer = self.peer(self.tui_binary, environment={"FOO_TUI_TEST_MARKER": str(marker)})
            peer.expect("Ready")
            peer.read_enabled.clear()
            try:
                self.assertGreater(peer.device.fill_output(), 0)
                self.submit(peer, "pressure")
                self.wait_for_marker(marker, "started")
                peer.send(b"\x03\x03")
            finally:
                peer.read_enabled.set()
            self.wait_for_marker(marker, "stopped")
            peer.expect("Cancelled")
            self.quit(peer)

    def wait_for_marker(self, marker, text):
        deadline = time.monotonic() + TIMEOUT
        while time.monotonic() < deadline:
            if marker.exists() and text in marker.read_text(encoding="utf-8"):
                return
            time.sleep(0.02)
        self.fail(f"runner did not report {text!r}")

    def test_tui_projected_tool_and_failure(self):
        peer = self.tui()
        start = self.submit(peer, "tools")
        peer.expect("Tool", start=start)
        peer.expect("fixture", start=start)
        peer.expect("tool complete", start=start)
        peer.expect("Completed", start=start)
        start = self.submit(peer, "failure")
        peer.expect("https://fixture.invalid rejected the request (HTTP 400)", start=start)
        self.quit(peer)

    def test_tui_controls_stay_in_transcript(self):
        peer = self.tui()
        start = self.submit(peer, "controls")
        peer.expect("safe-start", start=start)
        peer.expect("safe-end", start=start)
        peer.expect("Completed", start=start)
        rendered = peer.capture()[start:]
        self.assertNotIn(b"\x1b]2;", rendered)
        self.assertNotIn(b"\x1b[6n", rendered)
        self.quit(peer)

    def test_tui_long_transcript_and_rapid_resize(self):
        peer = self.tui()
        start = self.submit(peer, "long")
        peer.expect("line 199", start=start)
        peer.expect("Completed", start=start)
        before = peer.mark()
        peer.send(b"\x1b[5~")
        deadline = time.monotonic() + TIMEOUT
        while time.monotonic() < deadline:
            visible = re.findall(rb"line ([0-9]{3})(?![0-9])", peer.capture()[before:])
            if any(int(row) < 184 for row in visible):
                break
            time.sleep(0.02)
        else:
            self.fail("Page Up did not reveal an older transcript row")
        before = peer.mark()
        peer.resize(8, 3)
        if not IS_WINDOWS:
            peer.expect(b"\x1b[3;1H", start=before)
        peer.resize(36, 7)
        start = self.submit(peer, "after")
        peer.expect("answer: after", start=start)
        peer.expect("Completed", start=start)
        self.quit(peer)

    def test_tui_colour_disabled(self):
        peer = self.tui("--no-color")
        start = self.submit(peer, "tools")
        peer.expect("tool complete", start=start)
        self.quit(peer)
        if not IS_WINDOWS:
            self.assertIsNone(re.search(rb"\x1b\[(?:[3-9][0-9]|1[0-9]{2})(?:;[0-9]+)*m", peer.capture()))

    def test_tui_plain_fallback(self):
        env = {**os.environ, "NO_COLOR": "1"}
        result = subprocess.run(
            [self.tui_binary], input="plain 界\n".encode(), env=env,
            capture_output=True, timeout=TIMEOUT, check=True,
        )
        self.assertIn("answer: plain 界".encode(), result.stdout)
        self.assertNotIn(b"\x1b", result.stdout)
        self.assertEqual(result.stderr, b"")

    def rows(self, peer, start):
        """Visible picker rows since `start`, in render order, as (provider/id, marked favorite)."""
        return re.findall(rb"([>\s]) ([*\s]) (\S+/\S+)", peer.capture()[start:])

    def test_tui_model_picker_filters_pins_favorites_and_switches(self):
        peer = self.tui()
        peer.expect("Ready  fixture/fixture")
        start = self.submit(peer, "/model")
        peer.expect("Pick a model", start=start)
        peer.expect("fixture/fixture-mini", start=start)
        peer.expect("other/big", start=start)
        peer.expect("current", start=start)
        self.assertIn(b"200K", peer.capture()[start:])
        start = peer.mark()
        peer.send("mini")
        peer.expect("Model: mini", start=start)
        peer.expect("> " + "  fixture/fixture-mini", start=start)
        self.assertNotIn(b"other/big", peer.capture()[start:])
        start = peer.mark()
        peer.send(b"\x7f\x7f\x7f\x7f")
        peer.expect("other/big", start=start)
        start = peer.mark()
        peer.send(b"\x1b[B\x1b[B")
        peer.expect(">   other/big", start=start)
        start = peer.mark()
        peer.send(b"\x06")
        peer.expect("> * other/big", start=start)
        deadline = time.monotonic() + TIMEOUT
        while time.monotonic() < deadline:
            rows = self.rows(peer, start)
            if rows and rows[0][2] == b"other/big" and rows[0][1] == b"*":
                break
            time.sleep(0.02)
        else:
            self.fail(f"the favorite did not pin to the top: {peer.capture()[start:]!r}")
        start = peer.mark()
        peer.send("\r")
        peer.expect("model: other/big", start=start)
        self.assertNotIn(b"Pick a model", peer.capture()[start:])
        start = self.submit(peer, "which")
        peer.expect("model: big at https://other.invalid, 0 replay blocks", start=start)
        peer.expect("Completed  other/big", start=start)
        self.quit(peer)

    def test_tui_model_direct_switch_errors_and_busy(self):
        peer = self.tui()
        start = self.submit(peer, "/model nope/nope")
        peer.expect("unknown model nope/nope  fixture/fixture", start=start)
        start = self.submit(peer, "/model locked/any")
        peer.expect("no credential for locked. Run foo auth login locked or set LOCKED_API_KEY", start=start)
        start = self.submit(peer, "/model is a command")
        peer.expect("usage: /model [PROVIDER/MODEL]  fixture/fixture", start=start)
        peer.expect("> /model is a command", start=start)
        self.assertNotIn(b"model: fixture/is a command", peer.capture()[start:])
        peer.send(b"\x7f" * len("/model is a command"))
        start = self.submit(peer, "/model fixture-mini")
        peer.expect("model: fixture/fixture-mini", start=start)
        start = self.submit(peer, "slow")
        peer.expect("slow chunk 1", start=start)
        start = self.submit(peer, "/model other/big")
        peer.expect("busy  fixture/fixture-mini", start=start)
        peer.expect("> /model other/big", start=start)
        peer.send(b"\x03")
        peer.expect("Cancelled  fixture/fixture-mini", start=start)
        peer.send(b"\x7f" * len("/model other/big"))
        start = self.submit(peer, "which")
        peer.expect("model: fixture-mini at https://fixture.invalid", start=start)
        self.quit(peer)

    def test_tui_model_switch_converts_replay_history(self):
        peer = self.tui()
        start = self.submit(peer, "replay")
        peer.expect("Completed", start=start)
        start = self.submit(peer, "which")
        peer.expect("1 replay blocks", start=start)
        start = self.submit(peer, "/model other/big")
        peer.expect("model: other/big", start=start)
        start = self.submit(peer, "which")
        peer.expect("model: big at https://other.invalid, 0 replay blocks", start=start)
        self.quit(peer)

    def test_tui_model_picker_escape_resize_and_malformed_favorites(self):
        peer = self.tui("--many-models", "--favorites-malformed")
        start = self.submit(peer, "/model")
        peer.expect("Pick a model", start=start)
        peer.send(b"\x06")
        peer.expect("favorites file is malformed: /fixture/favorites.json", start=start)
        before = peer.mark()
        peer.send(b"\x1b[6~")
        peer.expect("Generated", start=before)
        before = peer.mark()
        peer.resize(40, 6)
        if not IS_WINDOWS:
            peer.expect(b"\x1b[2J", start=before)
        peer.expect("Model:", start=before)
        peer.resize(80, 18)
        peer.expect("Pick a model", start=before)
        if not IS_WINDOWS:
            peer.expect(b"\x1b[18;1H", start=before)
        peer.send(b"\x1b")
        # ConPTY repaints the picker after the resize, so judge Esc by the screen, not the bytes.
        screen = peer.expect_visible("Ready  fixture/fixture")
        self.assertNotIn("Pick a model", " ".join(screen), screen)
        start = self.submit(peer, "which")
        peer.expect("model: fixture at https://fixture.invalid", start=start)
        self.quit(peer)

    def test_tui_status_notice_wraps_and_drops_the_model_suffix_first(self):
        sentence = "no credential for locked. Run foo auth login locked or set LOCKED_API_KEY"
        for columns, rows in ((60, 18), (40, 10)):
            with self.subTest(size=(columns, rows)):
                peer = self.tui(columns=columns, rows=rows)
                peer.expect("Ready  fixture/fixture")
                self.submit(peer, "/model locked/any")
                screen = peer.expect_visible(sentence)
                joined = " ".join(line.strip() for line in screen if line.strip())
                self.assertNotIn("LOCKED_API_KEY  fixture/fixture", joined, screen)
                self.assertNotIn("Ready", joined, screen)
                start = self.submit(peer, "/model")
                peer.expect_visible("Esc closes")
                peer.send(b"\x1b")
                peer.expect("Ready  fixture/fixture", start=start)
                self.quit(peer)

    def test_tui_model_picker_with_nothing_ready_says_what_to_run(self):
        peer = self.tui("--no-ready-models", columns=60, rows=10)
        start = self.submit(peer, "/model")
        peer.expect("Pick a model", start=start)
        peer.expect("No model is ready. Run foo models --all", start=start)
        peer.expect("provider needs", start=start)
        self.assertNotIn(b"auth login", peer.capture()[start:])
        peer.send(b"\x1b")
        peer.expect("Ready  fixture/fixture", start=start)
        self.quit(peer)

    def test_tui_failed_favorite_save_is_not_shown_as_toggled(self):
        peer = self.tui("--favorites-unwritable")
        start = self.submit(peer, "/model")
        peer.expect("other/big", start=start)
        peer.send(b"\x1b[B\x1b[B")
        peer.expect(">   other/big", start=start)
        start = peer.mark()
        peer.send(b"\x06")
        peer.expect("could not write: /fixture/favorites.json", start=start)
        self.assertNotIn(b"> * other/big", peer.capture()[start:])
        peer.send(b"\x1b")
        self.quit(peer)

    def test_tui_without_models_reports_unavailable(self):
        peer = self.tui("--no-models")
        start = self.submit(peer, "/model")
        peer.expect("model switching is unavailable", start=start)
        self.quit(peer)

    def test_tui_tab_completes_a_command_with_its_argument_space(self):
        peer = self.tui()
        start = peer.mark()
        peer.send("/mo")
        peer.expect("> /model [PROVIDER/MODEL]  switch models, or pick one", start=start)
        peer.expect("Tab completes, Enter runs, Esc dismisses", start=start)
        start = peer.mark()
        peer.send("\t")
        # ConPTY drops a trailing space when it repaints, so the space shows once text follows it.
        screen = peer.expect_visible("Ready  fixture/fixture")
        self.assertNotIn("switch models", "\n".join(screen), screen)
        start = peer.mark()
        peer.send("x")
        peer.expect_visible("> /model x")
        start = self.submit(peer, "")
        peer.expect("unknown model fixture/x", start=start)
        peer.send("/mo")
        peer.expect_visible("Tab completes")
        start = peer.mark()
        peer.send("\t\r")
        peer.expect("Pick a model", start=start)
        peer.send(b"\x1b")
        peer.expect("Ready  fixture/fixture", start=start)
        self.quit(peer)

    def test_tui_enter_runs_the_highlighted_completion(self):
        peer = self.tui()
        start = peer.mark()
        peer.send("/m")
        peer.expect("Tab completes", start=start)
        peer.send("\r")
        peer.expect("Pick a model", start=start)
        peer.send(b"\x1b")
        self.quit(peer)

    def test_tui_slash_lists_every_command_and_arrows_move_the_highlight(self):
        peer = self.tui()
        start = peer.mark()
        peer.send("/")
        screen = peer.expect_visible("Tab completes")
        joined = "\n".join(screen)
        for usage in ("> /model [PROVIDER/MODEL]", "  /quit", "  /hotkeys", "  /config", "  /logout [PROVIDER]",
                      "  /login [PROVIDER]", "  /copy", "  /thinking [LEVEL]", "  /reload",
                      "  /mcp [reconnect|enable|disable SERVER]"):
            self.assertIn(usage, joined, screen)
        start = peer.mark()
        peer.send(b"\x1b[B")
        peer.expect("> /quit", start=start)
        peer.send("\r")
        self.restored(peer)
        if not IS_WINDOWS:
            peer.expect(b"\x1b[?1049l")

    def test_tui_escape_dismisses_completion_and_enter_sends_the_prompt(self):
        peer = self.tui()
        start = peer.mark()
        peer.send("/q")
        peer.expect("> /quit", start=start)
        start = peer.mark()
        peer.send(b"\x1b")
        peer.expect("Ready  fixture/fixture", start=start)
        screen = peer.expect_visible("Ready  fixture/fixture")
        self.assertNotIn("leave foo", "\n".join(screen), screen)
        start = self.submit(peer, "")
        peer.expect("answer: /q", start=start)
        peer.expect("Completed", start=start)
        self.quit(peer)

    def test_tui_tab_without_a_completion_inserts_a_space(self):
        peer = self.tui()
        start = peer.mark()
        peer.send("a\tb")
        peer.expect("> a b", start=start)
        start = self.submit(peer, "")
        peer.expect("answer: a b", start=start)
        self.quit(peer)

    def test_tui_quit_and_exit_restore_the_terminal(self):
        for command in ("/quit", "/exit"):
            with self.subTest(command=command):
                peer = self.tui()
                self.submit(peer, command)
                self.restored(peer)
                if not IS_WINDOWS:
                    peer.expect(b"\x1b[?1049l")

    def test_tui_quit_while_a_run_is_active(self):
        peer = self.tui()
        start = self.submit(peer, "slow")
        peer.expect("slow chunk 1", start=start)
        self.submit(peer, "/exit")
        self.restored(peer)

    def test_tui_zero_argument_command_with_an_argument_is_usage(self):
        peer = self.tui()
        start = self.submit(peer, "/quit now")
        peer.expect("usage: /quit  fixture/fixture", start=start)
        peer.expect("> /quit now", start=start)
        self.quit(peer)

    @unittest.skipIf(IS_WINDOWS, "this fixture spells Ctrl+Enter as xterm enhanced input")
    def test_tui_hotkeys_lists_keys_and_commands_as_host_text(self):
        peer = self.tui("--keys", columns=100, rows=30)
        peer.send("/hotkeys")
        peer.send(b"\x1b[13;5u")
        # The last registry row, so the frame that holds the whole list has been drawn.
        screen = peer.expect_visible("list MCP servers, or control one")
        joined = "\n".join(screen)
        for text in ("ctrl+enter", "submit the prompt", "page up, page down", "escape",
                     "/model [PROVIDER/MODEL]", "/quit, /exit", "/hotkeys", "/config"):
            self.assertIn(text, joined, screen)
        self.quit(peer, b"\x03")

    def test_tui_config_is_host_text_the_model_never_sees(self):
        peer = self.tui()
        start = self.submit(peer, "/config")
        peer.expect('"credential": "[redacted]"', start=start)
        start = self.submit(peer, "history")
        peer.expect("history: 0 previous prompts", start=start)
        self.quit(peer)

    def test_tui_config_runs_while_busy_and_reports_unavailable(self):
        peer = self.tui()
        start = self.submit(peer, "slow")
        peer.expect("slow chunk 1", start=start)
        start = self.submit(peer, "/config")
        peer.expect('"provider": "fixture"', start=start)
        peer.send(b"\x03")
        peer.expect("Cancelled", start=start)
        self.quit(peer)
        peer = self.tui("--no-config")
        start = self.submit(peer, "/config")
        peer.expect("configuration is unavailable", start=start)
        self.quit(peer)

    def test_tui_logout_picker_lists_stored_logins_and_logs_out(self):
        peer = self.tui()
        start = self.submit(peer, "/logout")
        peer.expect("Pick a login to remove", start=start)
        peer.expect("> fixture", start=start)
        peer.expect("api_key", start=start)
        peer.expect("other", start=start)
        peer.expect("expires in 3h", start=start)
        self.assertNotIn(b"fixture-mini", peer.capture()[start:])
        start = peer.mark()
        peer.send("oth")
        peer.expect("Provider: oth", start=start)
        peer.expect("> other", start=start)
        start = peer.mark()
        peer.send(b"\x06")
        peer.send("\r")
        peer.expect("logged out of other", start=start)
        screen = peer.expect_visible("logged out of other")
        self.assertNotIn("Pick a login", " ".join(screen), screen)
        start = self.submit(peer, "/logout")
        peer.expect("> fixture", start=start)
        screen = peer.expect_visible("Pick a login to remove")
        self.assertNotIn("other", "\n".join(screen[:-1]), screen)
        peer.send(b"\x1b")
        peer.expect("Ready  fixture/fixture", start=start)
        self.quit(peer)

    def test_tui_logout_direct_unknown_usage_and_busy(self):
        peer = self.tui()
        start = self.submit(peer, "/logout other")
        peer.expect("logged out of other", start=start)
        start = self.submit(peer, "/logout other")
        peer.expect("not logged in to other", start=start)
        start = self.submit(peer, "/logout nope")
        peer.expect("not logged in to nope", start=start)
        start = self.submit(peer, "/logout a b")
        peer.expect("usage: /logout [PROVIDER]", start=start)
        peer.expect("> /logout a b", start=start)
        peer.send(b"\x7f" * len("/logout a b"))
        start = self.submit(peer, "slow")
        peer.expect("slow chunk 1", start=start)
        start = self.submit(peer, "/logout fixture")
        peer.expect("busy  fixture/fixture", start=start)
        peer.expect("> /logout fixture", start=start)
        peer.send(b"\x03")
        peer.expect("Cancelled", start=start)
        peer.send(b"\x7f" * len("/logout fixture"))
        start = self.submit(peer, "/logout")
        peer.expect("> fixture", start=start)
        peer.send(b"\x1b")
        self.quit(peer)

    def test_tui_logout_picker_refuses_a_provider_it_cannot_hold(self):
        peer = self.tui("--long-login")
        start = self.submit(peer, "/logout")
        peer.expect("Pick a login to remove", start=start)
        start = peer.mark()
        peer.send("xxx")
        peer.expect("> xxx", start=start)
        start = peer.mark()
        peer.send("\r")
        peer.expect("provider name is too long", start=start)
        self.assertNotIn(b"logged out of", peer.capture()[start:])
        peer.send(b"\x1b")
        start = self.submit(peer, "/logout")
        peer.expect("> fixture", start=start)
        peer.expect("xxxxxxxx", start=start)
        peer.send(b"\x1b")
        self.quit(peer)

    def test_tui_copy_writes_the_last_answer_with_osc_52(self):
        peer = self.tui()
        start = self.submit(peer, "/copy")
        peer.expect("nothing to copy  fixture/fixture", start=start)
        peer.expect("> /copy", start=start)
        self.assertNotIn(b"\x1b]52;", peer.capture())
        peer.send(b"\x7f" * len("/copy"))
        start = self.submit(peer, "copy 界")
        peer.expect("answer: copy 界", start=start)
        peer.expect("Completed", start=start)
        start = self.submit(peer, "/copy")
        offset = peer.expect(b"\x1b]52;c;" + base64.b64encode("answer: copy 界".encode()) + b"\x07", start=start)
        peer.expect("copied", start=offset)
        start = self.submit(peer, "/copy now")
        peer.expect("usage: /copy", start=start)
        peer.send(b"\x7f" * len("/copy now"))
        start = self.submit(peer, "slow")
        peer.expect("slow chunk 1", start=start)
        start = self.submit(peer, "/copy")
        offset = peer.expect(b"\x1b]52;c;" + base64.b64encode("answer: copy 界".encode()) + b"\x07", start=start)
        peer.expect("copied", start=offset)
        peer.send(b"\x03")
        peer.expect("Cancelled", start=start)
        self.quit(peer)

    def test_tui_thinking_shows_sets_and_refuses_levels(self):
        peer = self.tui(columns=120)
        start = self.submit(peer, "/thinking")
        peer.expect("thinking: not set, the model options decide", start=start)
        start = self.submit(peer, "/thinking huge")
        peer.expect("unknown thinking level huge; use one of none, minimal, low, medium, high, max, xhigh", start=start)
        peer.expect("> /thinking huge", start=start)
        peer.send(b"\x7f" * len("huge"))
        start = self.submit(peer, "xhigh")
        peer.expect("thinking set to xhigh", start=start)
        start = self.submit(peer, "/thinking")
        peer.expect("thinking: xhigh", start=start)
        start = self.submit(peer, "level")
        peer.expect("level: xhigh on fixture", start=start)
        peer.expect("Completed", start=start)
        start = self.submit(peer, "/model fixture-mini")
        peer.expect("model: fixture/fixture-mini", start=start)
        start = self.submit(peer, "level")
        peer.expect("level: xhigh on fixture-mini", start=start)
        peer.expect("Completed", start=start)
        start = self.submit(peer, "/thinking a b")
        peer.expect("usage: /thinking [LEVEL]", start=start)
        peer.send(b"\x7f" * len("/thinking a b"))
        start = self.submit(peer, "slow")
        peer.expect("slow chunk 1", start=start)
        start = self.submit(peer, "/thinking low")
        peer.expect("busy  fixture/fixture-mini", start=start)
        peer.expect("> /thinking low", start=start)
        peer.send(b"\x03")
        peer.expect("Cancelled", start=start)
        peer.send(b"\x7f" * len("/thinking low"))
        start = self.submit(peer, "level")
        peer.expect("level: xhigh on fixture-mini", start=start)
        self.quit(peer)

        peer = self.tui("--anthropic", columns=120)
        start = self.submit(peer, "/thinking minimal")
        peer.expect("anthropic_messages does not take thinking level minimal; use one of none, low, medium, high, max",
                    start=start)
        peer.send(b"\x7f" * len("/thinking minimal"))
        start = self.submit(peer, "/thinking max")
        peer.expect("thinking set to max", start=start)
        self.quit(peer)

        peer = self.tui("--thinking-journal-fails")
        start = self.submit(peer, "/thinking low")
        peer.expect("the journal rejected the reasoning record", start=start)
        start = self.submit(peer, "level")
        peer.expect("level: unset on fixture", start=start)
        self.quit(peer)

        peer = self.tui("--no-thinking")
        start = self.submit(peer, "/thinking")
        peer.expect("thinking is unavailable", start=start)
        self.quit(peer)

    def test_tui_logout_picker_with_nothing_stored_and_without_auth(self):
        peer = self.tui(columns=60, rows=10)
        self.submit(peer, "/logout fixture")
        start = self.submit(peer, "/logout other")
        peer.expect("logged out of other", start=start)
        start = self.submit(peer, "/logout")
        peer.expect("No stored login. Run foo auth login to add one", start=start)
        peer.send(b"\x1b")
        peer.expect("Ready  fixture/fixture", start=start)
        self.quit(peer)
        peer = self.tui("--no-auth")
        start = self.submit(peer, "/logout")
        peer.expect("logout is unavailable", start=start)
        self.quit(peer)

    def test_tui_login_lists_providers_as_host_text(self):
        peer = self.tui()
        start = self.submit(peer, "/login")
        peer.expect("PROVIDER  LOGIN", start=start)
        peer.expect("fixture   api-key", start=start)
        start = self.submit(peer, "history")
        peer.expect("history: 0 previous prompts", start=start)
        self.quit(peer)

    def test_tui_mcp_lists_servers_and_controls_one(self):
        peer = self.tui()
        start = self.submit(peer, "/mcp")
        peer.expect("MCP servers", start=start)
        screen = peer.expect_visible("broken  stdio  not connected")
        joined = "\n".join(screen)
        for row in ("pipe    stdio  not connected", "web     http   not connected"):
            self.assertIn(row, joined, screen)
        start = self.submit(peer, "/mcp reconnect web")
        peer.expect("web: connected", start=start)
        start = self.submit(peer, "/mcp disable pipe")
        peer.expect("pipe: disabled", start=start)
        self.submit(peer, "/mcp reconnect pipe")
        start = self.submit(peer, "/mcp")
        peer.expect_visible("pipe    stdio  disabled")
        start = self.submit(peer, "/mcp enable pipe")
        peer.expect("pipe: not connected", start=start)
        start = self.submit(peer, "/mcp reconnect broken")
        peer.expect("broken: failed", start=start)
        start = self.submit(peer, "/mcp")
        peer.expect_visible("broken  stdio  failed")
        screen = peer.expect_visible("web     http   connected")
        start = self.submit(peer, "history")
        peer.expect("history: 0 previous prompts", start=start)
        self.quit(peer)

    def test_tui_login_reads_a_hidden_api_key_and_never_shows_it(self):
        key = "sk-FIXTURE-6f1d2c9e"
        with tempfile.TemporaryDirectory(prefix="foo-tui-login-") as directory:
            stored = Path(directory) / "key"
            peer = self.peer(self.tui_binary, environment={"FOO_TUI_TEST_KEY_FILE": str(stored)})
            peer.expect("Ready")
            start = self.submit(peer, "/login fixture")
            peer.expect("API key for fixture: Enter saves, Esc cancels", start=start)
            start = peer.mark()
            peer.send(key[:4])
            peer.send(b"\x1b[200~" + key[4:].encode() + b"\n\x1b[201~")
            peer.expect("> " + "•" * len(key), start=start)
            peer.send(b"\x7fe")
            peer.send("\r")
            peer.expect("logged in to fixture", start=start)
            self.assertEqual(stored.read_text(encoding="utf-8"), key)
            start = self.submit(peer, "history")
            peer.expect("history: 0 previous prompts", start=start)
            self.quit(peer)
            captured = peer.capture()
            self.assertNotIn(key[:8].encode(), captured)
            self.assertNotIn(key[-8:].encode(), captured)

    def test_tui_login_escape_cancels_and_failures_are_sentences(self):
        peer = self.tui()
        start = self.submit(peer, "/login fixture")
        peer.expect("API key for fixture", start=start)
        peer.send("sk-SECRET-cancelled")
        start = peer.mark()
        peer.send(b"\x1b")
        peer.expect("login cancelled", start=start)
        start = self.submit(peer, "")
        peer.expect("Ready  fixture/fixture", start=start)
        self.assertNotIn(b"answer:", peer.capture()[start:])
        start = self.submit(peer, "/login fixture")
        peer.expect("API key for fixture", start=start)
        start = peer.mark()
        peer.send(b"\x03")
        peer.expect("login cancelled", start=start)
        start = self.submit(peer, "/login nope")
        peer.expect("unknown provider nope. Run /login to list providers", start=start)
        start = self.submit(peer, "/login locked")
        peer.send("k\r")
        peer.expect("cannot use authentication store in /fixture: UnsafeStore", start=start)
        self.assertNotIn(b"SECRET", peer.capture())
        start = self.submit(peer, "slow")
        peer.expect("slow chunk 1", start=start)
        start = self.submit(peer, "/login fixture")
        peer.expect("busy  fixture/fixture", start=start)
        peer.send(b"\x03")
        peer.expect("Cancelled", start=start)
        self.quit(peer)
        peer = self.tui("--no-login")
        start = self.submit(peer, "/login")
        peer.expect("login is unavailable", start=start)
        self.quit(peer)

    def test_tui_login_oauth_shows_the_url_waits_and_succeeds(self):
        directory = tempfile.TemporaryDirectory(prefix="foo-tui-oauth-")
        self.addCleanup(directory.cleanup)
        release = Path(directory.name) / "release"
        peer = self.peer(self.tui_binary, environment={"FOO_TUI_TEST_LOGIN_RELEASE": str(release)})
        peer.expect("Ready")
        start = self.submit(peer, "/login oauth")
        peer.expect("Open this URL to log in:", start=start)
        peer.expect("https://fixture.invalid/authorize?state=1", start=start)
        peer.expect("waiting for login  fixture/fixture", start=start)
        start = self.submit(peer, "hello")
        peer.expect("busy  fixture/fixture", start=start)
        peer.expect("> hello", start=start)
        peer.send(b"\x7f" * len("hello"))
        peer.expect_visible("waiting for login")
        start = self.submit(peer, "/logout fixture")
        peer.expect("busy  fixture/fixture", start=start)
        peer.send(b"\x7f" * len("/logout fixture"))
        peer.expect_visible("waiting for login")
        start = self.submit(peer, "/config")
        peer.expect('"provider": "fixture"', start=start)
        self.assertNotIn(b"logged in to oauth", peer.capture())
        release.touch()
        peer.expect("logged in to oauth", start=start)
        start = self.submit(peer, "history")
        peer.expect("history: 0 previous prompts", start=start)
        self.quit(peer)

    def test_tui_login_oauth_cancel_failure_and_teardown(self):
        # The release file is never created, so only a cancel or teardown ends the flow.
        directory = tempfile.TemporaryDirectory(prefix="foo-tui-oauth-")
        self.addCleanup(directory.cleanup)
        never = Path(directory.name) / "never"
        peer = self.peer(self.tui_binary, environment={"FOO_TUI_TEST_LOGIN_RELEASE": str(never)})
        peer.expect("Ready")
        start = self.submit(peer, "/login oauth")
        peer.expect("waiting for login", start=start)
        start = peer.mark()
        peer.send(b"\x03")
        peer.expect("login cancelled", start=start)
        start = self.submit(peer, "after")
        peer.expect("answer: after", start=start)
        self.assertNotIn(b"logged in to oauth", peer.capture())
        start = self.submit(peer, "/login denied")
        peer.expect("Open https://fixture.invalid/device and enter code ABCD-1234", start=start)
        peer.expect("login for denied was not completed", start=start)
        start = self.submit(peer, "/login oauth")
        peer.expect("waiting for login", start=start)
        self.quit(peer)

    def test_tui_mcp_unknown_server_usage_busy_and_unavailable(self):
        peer = self.tui()
        start = self.submit(peer, "/mcp reconnect nope")
        peer.expect("unknown MCP server nope", start=start)
        start = self.submit(peer, "/mcp restart web")
        peer.expect("usage: /mcp [reconnect|enable|disable SERVER]", start=start)
        peer.expect("> /mcp restart web", start=start)
        peer.send(b"\x7f" * len("/mcp restart web"))
        start = self.submit(peer, "/mcp web")
        peer.expect("> /mcp web", start=start)
        peer.expect_visible("usage: /mcp [reconnect|enable|disable SERVER]")
        peer.send(b"\x7f" * len("/mcp web"))
        start = self.submit(peer, "slow")
        peer.expect("slow chunk 1", start=start)
        start = self.submit(peer, "/mcp")
        peer.expect("busy  fixture/fixture", start=start)
        peer.expect("> /mcp", start=start)
        peer.send(b"\x7f" * len("/mcp"))
        start = self.submit(peer, "/mcp reconnect web")
        peer.expect("> /mcp reconnect web", start=start)
        peer.expect_visible("busy  fixture/fixture")
        peer.send(b"\x03")
        peer.expect("Cancelled", start=start)
        peer.send(b"\x7f" * len("/mcp reconnect web"))
        start = self.submit(peer, "/mcp")
        peer.expect("MCP servers", start=start)
        peer.expect_visible("web     http   not connected")
        self.quit(peer)
        peer = self.tui("--no-mcp")
        start = self.submit(peer, "/mcp")
        peer.expect("MCP is unavailable", start=start)
        self.quit(peer)
        peer = self.tui("--no-mcp-servers")
        start = self.submit(peer, "/mcp")
        peer.expect("no MCP servers configured", start=start)
        start = self.submit(peer, "next")
        peer.expect("answer: next", start=start)
        self.assertNotIn(b"/mcpnext", peer.capture()[start:])
        self.quit(peer)

    def test_tui_reload_rebinds_keys_colors_and_the_model(self):
        peer = self.tui()
        start = self.submit(peer, "which")
        peer.expect("model: fixture at https://fixture.invalid", start=start)
        start = self.submit(peer, "/reload")
        self.assertColored(peer, "configuration reloaded", 36, start)
        # The reply drawn before the reload is drawn again in the reloaded assistant color.
        self.assertColored(peer, "model: fixture at https://fixture.invalid", 33, start)
        start = self.submit(peer, "which")
        peer.expect("model: fixture at https://reloaded.invalid", start=start)
        self.assertColored(peer, "Completed  fixture/fixture", 36, start)
        start = self.submit(peer, "history")
        peer.expect("history: 2 previous prompts", start=start)
        self.quit(peer, b"\x11")

    def test_tui_reload_failure_busy_and_unavailable(self):
        peer = self.tui("--reload-fails", columns=100)
        start = self.submit(peer, "/reload")
        peer.expect("config invalid_json from file at /fixture/.foo/config.json", start=start)
        start = self.submit(peer, "which")
        peer.expect("model: fixture at https://fixture.invalid", start=start)
        start = self.submit(peer, "slow")
        peer.expect("slow chunk 1", start=start)
        start = self.submit(peer, "/reload")
        peer.expect("> /reload", start=start)
        peer.expect_visible("busy  fixture/fixture")
        peer.send(b"\x7f" * len("/reload"))
        peer.send(b"\x03")
        peer.expect("Cancelled", start=start)
        self.quit(peer)
        peer = self.tui("--no-reload")
        start = self.submit(peer, "/reload")
        peer.expect("reload is unavailable", start=start)
        self.quit(peer)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("native", type=Path)
    parser.add_argument("tui", type=Path)
    parser.add_argument("--artifacts", type=Path)
    args = parser.parse_args()
    NativeScenarios.native_binary = args.native.resolve()
    NativeScenarios.tui_binary = args.tui.resolve()
    NativeScenarios.artifacts = args.artifacts
    unittest.main(argv=[sys.argv[0], "-v"])

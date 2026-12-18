"""validate.sh's TLS session resumption probe, in the opt-in tls_check section.

Drives the real tls_resumption_probe() with `openssl` and `timeout` replaced on PATH, so
nothing listens on a port. The stand-in s_client behaves like the real one where the probe
depends on it: a TLS 1.3 server sends its session ticket after the handshake, so the ticket
only reaches a client that is still reading once its own input has ended (-ign_eof).
"""

import os
import pathlib
import re
import shutil
import subprocess
import tempfile
import time
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[2]

PROBE = re.search(r"^tls_resumption_probe\(\) \{\n.*?^\}", (ROOT / "scripts/validate.sh").read_text(),
                  re.MULTILINE | re.DOTALL)[0]

# s_client as the probe sees it. TICKET: the server sends a ticket, which -sess_out keeps only
# with -ign_eof. RESUME: the server resumes a session presented with -sess_in. HANG: the server
# ignores Connection: close, so the client is still waiting when it is killed.
S_CLIENT = r'''#!/usr/bin/env bash
set -u
stdin=$(cat)
{ printf 'CALL'; printf ' %s' "$@"; printf '\n'; printf 'STDIN %q\n' "$stdin"; } >> "$FAKE_LOG"
ign_eof=no sess_out="" sess_in=""
while [ $# -gt 0 ]; do
    case "$1" in
        -ign_eof) ign_eof=yes ;;
        -sess_out) sess_out=$2; shift ;;
        -sess_in) sess_in=$2; shift ;;
    esac
    shift
done
if [ -n "$sess_out" ] && [ "$ign_eof" = yes ] && [ "$TICKET" = yes ]; then
    printf -- '-----BEGIN SSL SESSION PARAMETERS-----\nMAo=\n-----END SSL SESSION PARAMETERS-----\n' > "$sess_out"
fi
if [ -n "$sess_in" ]; then
    [ -s "$sess_in" ] || exit 1
    if [ "$RESUME" = yes ]; then kind=Reused; else kind=New; fi
    printf -- '---\n%s, TLSv1.3, Cipher is TLS_AES_256_GCM_SHA384\n' "$kind"
fi
if [ "$HANG" = yes ]; then exec sleep 30; fi
'''

# The real timeout, cut to half a second so a hanging server costs the test nothing.
TIMEOUT = r'''#!/usr/bin/env bash
printf 'TIMEOUT %s\n' "$1" >> "$FAKE_LOG"
shift
exec {real} 0.5 "$@"
'''


class ResumptionProbeTests(unittest.TestCase):
    def probe(self, ticket=True, resume=True, hang=False):
        """Run the probe once; returns (stdout, log lines, seconds taken)."""
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            stubs = tmp / "bin"
            stubs.mkdir()
            (stubs / "openssl").write_text(S_CLIENT)
            (stubs / "timeout").write_text(TIMEOUT.format(real=shutil.which("timeout")))
            for stub in stubs.iterdir():
                stub.chmod(0o755)
            scratch = tmp / "scratch"
            scratch.mkdir()
            log = tmp / "log"
            log.touch()
            script = ("set -euo pipefail\nPASS=0\nTLS_CHECK_PORT=9000\n" + PROBE
                      + '\ntls_resumption_probe docs\necho "PASS=$PASS"\n')
            env = {**os.environ, "PATH": f"{stubs}:{os.environ['PATH']}", "TMPDIR": str(scratch),
                   "FAKE_LOG": str(log), "TICKET": "yes" if ticket else "no",
                   "RESUME": "yes" if resume else "no", "HANG": "yes" if hang else "no"}
            started = time.monotonic()
            result = subprocess.run(["bash", "-c", script], env=env, capture_output=True, text=True,
                                    timeout=60, check=False)
            took = time.monotonic() - started
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(list(scratch.iterdir()), [], "the session file is left behind")
            return result.stdout, log.read_text().splitlines(), took

    def test_a_ticket_sent_after_the_handshake_is_kept_and_resumes(self):
        out, _, _ = self.probe()
        self.assertIn("PASS [tls_check session resumption]", out)
        self.assertIn("PASS=1", out)

    def test_no_ticket_is_reported_as_none_received_and_nothing_reconnects(self):
        out, log, _ = self.probe(ticket=False)
        self.assertIn("NOTE [tls_check session resumption]: no session ticket received", out)
        self.assertIn("PASS=0", out)
        self.assertEqual(len([line for line in log if line.startswith("CALL")]), 1)

    def test_a_ticket_the_second_connection_does_not_resume_has_its_own_note(self):
        out, _, _ = self.probe(resume=False)
        self.assertIn("NOTE [tls_check session resumption]: a session ticket was received, but", out)
        self.assertNotIn("no session ticket received", out)
        self.assertIn("PASS=0", out)

    def test_both_connections_send_a_request_that_asks_the_server_to_close(self):
        _, log, _ = self.probe()
        calls = [line.split() for line in log if line.startswith("CALL")]
        bodies = [line for line in log if line.startswith("STDIN")]
        self.assertEqual(len(calls), 2)
        for call, body in zip(calls, bodies):
            self.assertIn("-ign_eof", call)
            self.assertIn("GET /json/1 HTTP/1.1", body)
            self.assertIn("Connection: close", body)
        first, second = calls
        self.assertEqual(first[first.index("-sess_out") + 1], second[second.index("-sess_in") + 1])

    def test_a_server_that_ignores_the_close_is_ended_by_the_timeout_and_still_resumes(self):
        out, log, took = self.probe(hang=True)
        self.assertIn("PASS [tls_check session resumption]", out)
        self.assertEqual(len([line for line in log if line.startswith("TIMEOUT")]), 2)
        self.assertLess(took, 10)


if __name__ == "__main__":
    unittest.main()

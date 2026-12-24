#!/usr/bin/env bash
# run-tests: no-host-screen: parse proof tools without executing any of them
# run-tests: inputs richos/app/scripts/tool-sandbox.test.sh docs/measurements/mutant-concurrency-2026-09-10/tools/ab-original-vs-converted.sh docs/verification/activation-2026-09-06/focus-probe.sh docs/verification/activation-2026-09-06/real-launch-proof.sh docs/verification/certification-frank-round5-suite-logs-2026-09-11/canary-deletion.sh docs/verification/certification-frank-round5-suite-logs-2026-09-11/retract-attack.sh docs/verification/certification-sage-runner-round-2026-09-12-logs/does-any-probe-reach-the-operators-registry.sh docs/verification/certification-sage-runner-round-2026-09-12-logs/hide-a-probe-from-the-runner.sh docs/verification/certification-sage-runner-round-2026-09-12-logs/the-gate-depends-on-local-branches.sh docs/verification/finish-row-owner-resolution-2026-09-10/make-mutant-engine.sh docs/verification/finish-row-owner-resolution-2026-09-10/run-live-proof.sh docs/verification/first-run-provisioning-2026-09-01/scripts/app-first-run.sh docs/verification/first-run-provisioning-2026-09-01/scripts/fresh-install.sh docs/verification/first-run-provisioning-2026-09-01/scripts/refusals.sh docs/verification/first-run-setup-2026-09-02/scripts/failure-paths.sh docs/verification/first-run-setup-2026-09-02/scripts/fresh-install.sh docs/verification/first-run-setup-2026-09-02/scripts/gap-proof.sh docs/verification/protected-ref-notice-owner-2026-09-14-logs/check-reverted.sh docs/verification/protected-ref-notice-owner-2026-09-14-logs/demo.sh docs/verification/round7-fixes-2026-09-12-logs/m3-run-new-checks-on-base-code.sh docs/verification/round7-fixes-2026-09-12-logs/run-new-checks-on-base-code.sh docs/verification/shipped-artifact-privacy-2026-09-04/sweep.sh docs/verification/unevaluated-payload-notice-2026-09-05/raw/cost-harness.sh
# run-tests: covers docs/measurements/mutant-concurrency-2026-09-10/tools/ab-original-vs-converted.sh docs/verification/activation-2026-09-06/focus-probe.sh docs/verification/activation-2026-09-06/real-launch-proof.sh docs/verification/certification-frank-round5-suite-logs-2026-09-11/canary-deletion.sh docs/verification/certification-frank-round5-suite-logs-2026-09-11/retract-attack.sh docs/verification/certification-sage-runner-round-2026-09-12-logs/does-any-probe-reach-the-operators-registry.sh docs/verification/certification-sage-runner-round-2026-09-12-logs/hide-a-probe-from-the-runner.sh docs/verification/certification-sage-runner-round-2026-09-12-logs/the-gate-depends-on-local-branches.sh docs/verification/finish-row-owner-resolution-2026-09-10/make-mutant-engine.sh docs/verification/finish-row-owner-resolution-2026-09-10/run-live-proof.sh docs/verification/first-run-provisioning-2026-09-01/scripts/app-first-run.sh docs/verification/first-run-provisioning-2026-09-01/scripts/fresh-install.sh docs/verification/first-run-provisioning-2026-09-01/scripts/refusals.sh docs/verification/first-run-setup-2026-09-02/scripts/failure-paths.sh docs/verification/first-run-setup-2026-09-02/scripts/fresh-install.sh docs/verification/first-run-setup-2026-09-02/scripts/gap-proof.sh docs/verification/protected-ref-notice-owner-2026-09-14-logs/check-reverted.sh docs/verification/protected-ref-notice-owner-2026-09-14-logs/demo.sh docs/verification/round7-fixes-2026-09-12-logs/m3-run-new-checks-on-base-code.sh docs/verification/round7-fixes-2026-09-12-logs/run-new-checks-on-base-code.sh docs/verification/shipped-artifact-privacy-2026-09-04/sweep.sh docs/verification/unevaluated-payload-notice-2026-09-05/raw/cost-harness.sh
set -euo pipefail
cd "$(dirname "$0")/../../.."
python3 -B - <<'PY'
from pathlib import Path
import re
import subprocess

# These historical tools can launch applications and replace whole directories.
# Check the guards as source. Never execute a tool to see what it would delete.
suite = Path("richos/app/scripts/tool-sandbox.test.sh")
prefix = "# run-tests: covers "
tools = next(line[len(prefix):] for line in suite.read_text().splitlines() if line.startswith(prefix))
for path in tools.split():
    subprocess.run(["bash", "-n", path], check=True)
    source = Path(path).read_text()
    guards = 0
    for number, line in enumerate(source.splitlines(), 1):
        if "$(mktemp -d" in line and not line.lstrip().startswith("#"):
            if not re.fullmatch(r'\s*(\w+)="\$\(mktemp -d.*\)" && \[ -n "\$\1" \] \|\| exit 1', line):
                raise SystemExit(f"{path}:{number} must check mktemp status and output")
            guards += 1
        match = re.match(r'rm -rf (?:-- )?"\$(SIM|WORK|DST)"', line)
        if match:
            name = match[1]
            if name == "SIM" and 'SIM="$WORK/home"' in source:
                name = "WORK"
            guard = f'[ ! "${name}" -ef . ] && [ ! "${name}" -ef / ] || exit 1'
            if guard not in source.splitlines()[:number-1]:
                raise SystemExit(f"{path}:{number} must refuse the working directory and root")
            guards += 1
    if not guards:
        raise SystemExit(f"{path} has no checked sandbox")
PY
